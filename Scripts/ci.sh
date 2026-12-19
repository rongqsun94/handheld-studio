#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
reports="$root/.build/ci/reports"
jobs="${HANDHELD_BUILD_JOBS:-3}"
export HANDHELD_BUILD_JOBS="$jobs"
mkdir -p "$reports"
{ xcodebuild -version; swift --version; sw_vers; uname -m; } | tee "$reports/toolchain.log"

verify_swift_tests() {
    local log=$1 test
    shift
    if ! grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$log" ||
        grep -Eq 'Test .* skipped' "$log"; then
        printf 'Swift Testing must report a nonempty run with no skipped tests. See %s\n' "$log" >&2
        return 1
    fi
    for test in "$@"; do
        if ! grep -Eq "Test ${test}\\(.* passed" "$log"; then
            printf 'Required Swift test did not run: %s\n' "$test" >&2
            return 1
        fi
    done
}

verify_native_history() (
    if [[ "$(uname -m)" != arm64 ]]; then
        printf 'Historical macOS cores require an Apple silicon runner.\n' >&2
        exit 1
    fi
    candidate="${HANDHELD_CORES:-$root/Cores/arm64}"
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/handheld-native-history.XXXXXX")"
    archive="${HANDHELD_CI_LEGACY_MACOS_ZIP:-$scratch/historical-macos.zip}"
    storage_report="$reports/native-history-storage.json"
    record_storage() {
        python3 Scripts/check-release-ci-storage.py --project "$root" --report "$storage_report" \
            --phase "$1" --staging "$scratch" --archive "$archive"
    }
    cleanup() {
        local status=$? cleanup_status=0
        trap - EXIT
        record_storage verify-before-cleanup || cleanup_status=$?
        rm -rf -- "$scratch" || cleanup_status=1
        if (( status == 0 )); then status=$cleanup_status; fi
        exit "$status"
    }
    trap cleanup EXIT
    record_storage after-build

    archive_option=--archive
    if [[ -z "${HANDHELD_CI_LEGACY_MACOS_ZIP:-}" ]]; then archive_option=--download; fi
    legacy="$scratch/cores"
    fixtures="$root/.build/fixtures"
    python3 Scripts/prepare-historical-cores.py "$archive_option" "$archive" --output-dir "$legacy" \
        --core mgba_cheats_libretro.dylib --core melondsds_clock_libretro.dylib --core melondsds_opengl_libretro.dylib \
        --candidate "$candidate/mgba_cheats_libretro.dylib" --candidate "$candidate/melondsds_unified_libretro.dylib" \
        --fixture "$fixtures/dmg-acid2.gb" --fixture "$fixtures/conways-conquerors.gbc" \
        --fixture "$fixtures/varooom-3d.gba" --fixture "$fixtures/quina.nds" \
        | tee "$reports/native-history-inputs.log"
    record_storage verify-extracted

    mkdir "$scratch/tmp"
    export TMPDIR="$scratch/tmp/"
    raw_log="$reports/native-history-mgba.log"
    PYTHONOPTIMIZE=0 python3 Tests/mgba-unified-behavior.py --legacy "$legacy/mgba_cheats_libretro.dylib" \
        --unified "$candidate/mgba_cheats_libretro.dylib" 2>&1 | tee "$raw_log"
    for platform in GB GBC GBA; do
        if ! grep -Fqx "PASS $platform preserves the battery and restores working RAM and pixels in both directions" "$raw_log"; then
            printf 'Required historical mGBA round trip did not run: %s\n' "$platform" >&2
            exit 1
        fi
    done

    tests=(historicalDSReplayMatchesUnifiedCore dsClockMigrationLoadsSignedLegacySnapshotInRuntime
           releasedMGBASnapshotsWithoutStateFormatSurviveUpgrade)
    filter="$(IFS='|'; printf '%s' "${tests[*]}")"
    log="$reports/native-history-swift.log"
    HANDHELD_CORES="$candidate" HANDHELD_DS_LEGACY_CORES="$legacy" HANDHELD_MGBA_V0863_CORES="$legacy" \
        HANDHELD_DS_REPLAY_LEGACY_CORES="$legacy" HANDHELD_DS_REPLAY_VERIFIED_CORES="$candidate" \
        swift test --skip-build --no-parallel --filter "$filter" 2>&1 | tee "$log"
    verify_swift_tests "$log" "${tests[@]}"
)

verify_alert_catalogs() (
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/handheld-alert-catalogs.XXXXXX")"
    trap 'rm -r -- "$scratch"' EXIT
    for platform in Resources iPad; do
        mkdir "$scratch/$platform"
        xcrun xcstringstool compile "$platform/RuntimeAlerts.xcstrings" --output-directory "$scratch/$platform"
    done
    python3 - "$scratch" <<'PY'
import json
from pathlib import Path
import re
import subprocess
import sys

root = Path(sys.argv[1])
header = Path("Sources/RetroBridge/include/RetroBridge.h").read_text()
reasons = re.findall(r"RB_DS_LAUNCH_([A-Z0-9_]+) = ([0-9]+)", header)
ds_boot_reasons = {"NONE", "SECURE_AREA_NEEDS_BIOS", "SECURE_AREA_UNREADABLE"}
ds_launch_keys = {f"runtime.dsLaunch.reason.{value}" for name, value in reasons if name not in ds_boot_reasons}
if not ds_launch_keys:
    sys.exit("Could not find any structured DS launch reasons.")
ds_launch_keys.update(f"runtime.dsLaunch.{part}" for part in ("failed", "scale", "posix"))
shared = Path("Sources/StudioCoreSupport/Resources")
for language in ("zh-Hans", "en"):
    strings = shared / f"{language}.lproj" / "DSNativeLaunchAlerts.strings"
    translations = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", strings]))
    if translations.keys() != ds_launch_keys or any(not value.strip() for value in translations.values()):
        sys.exit(f"Incomplete shared {language} DS launch diagnostics: {sorted(ds_launch_keys ^ translations.keys())}")
    print(f"Verified shared DS launch diagnostics ({language}): {len(translations)} strings")

catalog_key = re.compile(r'"((?:runtime|player|ipad)\.[A-Za-z0-9.]+)"')
browser_placeholder = re.compile(r"\{[a-z]+\}")
for platform, sources in (("Resources", Path("Sources/HandheldStudio")), ("iPad", Path("iPad"))):
    source = json.loads(Path(platform, "RuntimeAlerts.xcstrings").read_text())["strings"]
    if any(key.startswith("runtime.dsLaunch.") for key in source):
        sys.exit(f"The {platform} catalog duplicates the shared DS launch diagnostics.")
    referenced_keys = {key for swift_file in sources.rglob("*.swift")
                       for key in catalog_key.findall(swift_file.read_text())}
    if not referenced_keys or referenced_keys - source.keys():
        sys.exit(f"Missing localized keys in {platform}: {sorted(referenced_keys - source.keys())}")
    for language in ("zh-Hans", "en"):
        strings = root / platform / f"{language}.lproj" / "RuntimeAlerts.strings"
        compiled = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", strings]))
        for key, entry in source.items():
            translation = entry.get("localizations", {}).get(language)
            if not translation or ("stringUnit" in translation and
                                   translation["stringUnit"]["value"] != compiled.get(key)):
                sys.exit(f"Missing or mismatched {language} string in {platform}: {key}")
        print(f"Verified {platform} RuntimeAlerts ({language}): {len(compiled)} strings")
    if platform == "iPad":
        for key, entry in source.items():
            if not key.startswith("runtime.lanUpload."):
                continue
            values = entry["localizations"]
            chinese = values["zh-Hans"]["stringUnit"]["value"]
            english = values["en"]["stringUnit"]["value"]
            if sorted(browser_placeholder.findall(chinese)) != sorted(browser_placeholder.findall(english)):
                sys.exit(f"Mismatched browser message placeholders: {key}")
PY
)

case "${1:-}" in
    fast)
        python3 Scripts/core-provenance.py verify-patch-inventory 2>&1 | tee "$reports/patch-inventory.log"
        python3 Tests/native-core-contract-behavior.py 2>&1 | tee "$reports/native-manifest-contract.log"
        verify_alert_catalogs 2>&1 | tee "$reports/alert-catalogs.log"
        # Select tests that build their data in-process and require no downloaded cores or ROMs.
        tests=(
            'ClassicBatteryTests'
            'CartridgeSaveFileTests'
            'BatteryCheckpointCadenceTests'
            'CPUFrameTests'
            'StateCompatibilityTests'
            'SnapshotPreviewTests'
            'PortableSnapshotContractTests'
            'ControllerInputMapperTests'
            'MacInputRouterTests'
            '(^|[./])videoFrameChangesStayOnThePlayerSurface'
            '(^|[./])threeDSMetalPresentationDefaultsToEligibleVulkanScalesAndHonorsOptOut'
            'GameBoyPrinterPaperTests'
            'RewindHistoryTests'
            'DSReplayDirectoryTests'
            'ModernLaunchAlertsTests'
            'ClassicROMInspectionTests'
            'ThreeDSTexturePackTests'
            'EReaderCardTests'
            'MacCartridgeSaveIOTests'
            '(^|[./])(portableClockFootersKeepPackedRegistersAndExpandLegacyTimestamp|failedReopenRestoresBothSaveFilesAndEarlierBackups|failedGameBoyRollbackKeepsBothErrorsAndTheRecoveryJournal|interruptedSaveWriteRecoversOriginalPairBeforeLaunch)'
            '(^|[./])(rawAndDeSmuMEKeepCartridgeBytes|noCashAcceptsUncompressedAndCheckedRunLengthData)'
            '(^|[./])threeDSArchiveIssuesCarryCodesAndDisplayAtTheAppBoundary'
            '(^|[./])switchDLCErrorsKeepTheirOriginalDiagnosticsAtTheAppBoundary'
            '(^|[./])archiveImportPreservesTypedContainerFailuresForLooseAndZippedBackups'
            '(^|[./])switchAddOnImportPublishesMatchingCompressedUpdatesAndPreservesOrdinaryReferences'
            '(^|[./])switchSplitBackupRejectsMissingDuplicateEmptyAndLinkedParts'
            '(^|[./])ryubingUpdateLaunchDefersOfflinePathsAndChecksTheNativeSelection'
            '(^|[./])(ryubingUpdateStore|switchMod|switchSaveTransfer|switchSaveSlots|switchWirelessSave)'
            '(^|[./])(threeDSUpdateStore|threeDSWirelessSave|wirelessUpdatePreflight|edenWireless|ryubingWireless)'
            '(^|[./])(azaharVulkanResolution|ryubingGameGraphics|edenMotionUsesOnly)'
            '(^|[./])dsMicrophonePulseSchedulesTheReleaseFrame'
            '(^|[./])dsMicrophonePulseCountsGuestFramesAcrossFastForwardBatches'
            '(^|[./])importsStereoMicrophoneClipAsBoundedMonoPCM'
            '(^|[./])softwareSessionAlerts'
            'PlaybackVolumeTests'
            'AudioRingTests'
            'EmulationCheatListTests'
            '(^|[./])captureAlertsKeepTheOriginalDiagnosticAndDistinguishEncoderAndFinalizationFailures'
            '(^|[./])cartridgePatch(Checksum|Store|Alerts)'
            '(^|[./])inputReplay(RoundTrips|Rejects|Enforces|Supports)'
            '(^|[./])replayAlertsDistinguishFileAndSessionFailures'
            '(^|[./])ds(SystemImages|Profiles|BootIssue|NetworkDNS|NetworkProfile)'
            '(^|[./])dsi(Cartridge|Profile|Companion|Alerts)'
            '(^|[./])softwareLaunchFailuresPreserveTypedDSBootDiagnostics'
            '(^|[./])nativeDSFailureUsesTheStructuredReasonAndPreservesDetails'
            '(^|[./])sharedDSLaunchAlertsRenderBothLanguagesAndKeepDiagnostics'
            '(^|[./])softwareWorkerReportsTypedDSCoreLoadFailure'
            '(^|[./])softwareDSWorkingImagesKeepTheirPerGameIdentityAndGuestChanges'
            '(^|[./])studioImportLaunchIntentPreservesSelectionAndOnlyAutoPlaysOneGame'
            '(^|[./])studioExternalEngineSelectionKeepsTheExistingPreferenceKeys'
            '(^|[./])studioSheetIdentityTracksTheGameActionAndRoom'
            '(^|[./])slot2BackgroundEjectPreservesNewerAttachmentAndRefreshesSelection'
            '(^|[./])(downloadPlayKeepsSaveLocksAndResolvesArchiveCommitOffMain|delayedDownloadPlayPublicationPreservesNewerLibraryEdit)'
            '(^|[./])(zipImport|cancelledZIPImport|concurrentZIPImports)'
            '(^|[./])(threeDSGameInspection|compressedThreeDSInspection|switchingThreeDSCompression)'
            '(^|[./])switchGameIdentification'
        )
        filter="$(IFS='|'; printf '%s' "${tests[*]}")"
        log="$reports/fast-swift.log"
        swift test --jobs "$jobs" --no-parallel --filter "$filter" \
            --skip 'dsClockMigrationLoadsSignedLegacySnapshotInRuntime|zipImportHandlesStoredROMsFromAllSixPlatformsWithLooseFiles' \
            2>&1 | tee "$log"
        verify_swift_tests "$log" sameSizeRequiresNonemptyDataAndPreservesEveryByte \
            dsSnapshotsCrossKnownRenderersButReplayRemainsRendererSpecific \
            preservesNativeRasterPixelsInPNG strictDecodeChecksFormatAndDimensionsBeforeRestoringPixels \
            boundedSnapshotReaderRejectsSparseAndNonRegularFiles macSnapshotsRejectInvalidStateFilesAndKeepSlotsWithBadPreviews \
            iPadQuickSavesKeepLegacyStateWhenAnOptionalPreviewCannotBeRead \
            iPadQuickSavesMigrateOnlyWithinTheVerifiedROMFirmwareAndTarget \
            iPadCoreStateCompatibilityRequiresTheLoadedManifestAndExactCapabilities \
            portableStateFormatOnlyExtendsSnapshotMatching malformedPortableContractDoesNotOverrideHistoricIdentity \
            azaharRebindHonorsTheDeclaredCapabilityAndFormat \
            quantizesTheStackedTouchScreenBounds routesKeyboardCommandsAndFreezesSeparatePlayerInputs videoFrameChangesStayOnThePlayerSurface \
            cpuFramePreparesDSUpperAndTouchPanes cpuFrameRemovesLowerScreenPaddingFor3DS \
            cpuFrameKeepsLinkPlayersInOrderAndRejectsUnexpectedDimensions cartridgePatchAlertsLocalizeFailuresAndPreserveChecksumDetails \
            keepsTouchAndMotionWithTheAcceptedFrameAndHonorsExplicitInput \
            threeDSMetalPresentationDefaultsToEligibleVulkanScalesAndHonorsOptOut \
            combinesGrayscaleStripsAndKeepsThePageIDUntilTheBottomMargin \
            byteLimitEvictsOldestAndReleasesSpaceAfterPopAndClear verifiedUnifiedDSKeepsLegacyReplayCohortsSeparate \
            rejectsASystemLinkBeforeOpeningTheIsolatedCore presentsStructuredLaunchErrorsWithTheirOriginalDetails \
            presentsDSBootFailuresThroughTheGenericAlertBoundary \
            macLaunchPreflightKeepsFailuresTypedBeforeOpeningTheCore presentsTypedMacLaunchDetailsAndMissingCoreName \
            rejectsWrongRegionBeforePreparingEitherGameSave \
            distinguishesInvalidCartridgeFilesFromMissingFilesAndSizeMismatches \
            exportProtectsOtherCartridgeDestinationsAndClockAliases \
            localizesRollbackFailuresAndKeepsUnderlyingDetails failedGameBoyRollbackKeepsBothErrorsAndTheRecoveryJournal \
            rawAndDeSmuMEKeepCartridgeBytes noCashAcceptsUncompressedAndCheckedRunLengthData \
            detectsClassicExtensionsBeforeAFileIsAvailable colorFlagClassifiesTheCartridgeIndependentlyOfStrictValidation \
            zipImportUsesTheGBColorFlagForLooseAndArchivedBackups \
            threeDSArchiveIssuesCarryCodesAndDisplayAtTheAppBoundary dsMicrophonePulseSchedulesTheReleaseFrame \
            dsMicrophonePulseCountsGuestFramesAcrossFastForwardBatches \
            importsStereoMicrophoneClipAsBoundedMonoPCM softwareSessionAlertsKeepNativeDiagnosticsAndLocalizeMissingDetails \
            softwareSessionAlertsPreserveTheBatteryFilenameAndCheatIssue softwareSessionAlertsDispatchNewPresentersAndKeepSystemErrors \
            switchDLCErrorsKeepTheirOriginalDiagnosticsAtTheAppBoundary \
            presentsEachSwitchUpdateValidationFailure presentsArchiveDetailsWithoutFlatteningStructuredCauses \
            archiveImportPreservesTypedContainerFailuresForLooseAndZippedBackups \
            switchAddOnImportPublishesMatchingCompressedUpdatesAndPreservesOrdinaryReferences \
            switchSplitBackupRejectsMissingDuplicateEmptyAndLinkedParts \
            ryubingUpdateLaunchDefersOfflinePathsAndChecksTheNativeSelection \
            ryubingUpdateStoreReportsUnreadableConfigurationAndPreservesItsBytes switchModAlertsPreserveNamesAndSystemDiagnostics \
            switchSaveTransferRejectsAnEmptyOrUnsafeSourceWithoutChangingProgress switchSaveTransferAlertsKeepValidationAndSystemDiagnostics \
            rejectsBrokenImagesAndPreservesInstalledPack \
            presentsStructuredStorageAndEngineConfigurationErrors preservesTheWirelessPlayerAndProfileDiagnostics \
            threeDSUpdateStoreReportsBusyWithoutChangingInstalledContent \
            threeDSUpdateStoreRefusesSymlinkedUpdateFolder threeDSWirelessSaveLeasesRejectConflictsAndReleaseAfterTransfer \
            wirelessUpdatePreflightKeepsBothPlayersStorageIsolated wirelessUpdatePreflightPreservesSynchronizationFailure \
            presentsThreeDSWirelessUpdatePhasesAndPreservesTheirCauses edenWirelessDLCChecksTheSelectedPlayersKeys \
            presentsIndependentSwitchWirelessContentChoices \
            ryubingWirelessContentRejectsIncorrectOrMissingPackBeforeChangingProfiles \
            ryubingWirelessContentRecoversInterruptedOverlayWhenFollowingIsOff \
            softwareLaunchFailuresPreserveTypedDSBootDiagnostics softwareDSWorkingImagesKeepTheirPerGameIdentityAndGuestChanges \
            nativeDSFailureUsesTheStructuredReasonAndPreservesDetails sharedDSLaunchAlertsRenderBothLanguagesAndKeepDiagnostics \
            softwareWorkerReportsTypedDSCoreLoadFailure \
            dsiCartridgeDistinguishesDSFullTWLAndTruncatedTWL dsiProfileSeedsOnceAndAdoptsOnlyItsOwnCompletedSave \
            dsiProfileDistinguishesMissingAndInvalidSaves dsiCompanionReportsMissingAndUnsupportedMacOS \
            dsiAlertsPreserveProfileAndCompanionDiagnostics \
            studioImportLaunchIntentPreservesSelectionAndOnlyAutoPlaysOneGame studioExternalEngineSelectionKeepsTheExistingPreferenceKeys \
            studioSheetIdentityTracksTheGameActionAndRoom \
            slot2BackgroundEjectPreservesNewerAttachmentAndRefreshesSelection \
            downloadPlayKeepsSaveLocksAndResolvesArchiveCommitOffMain delayedDownloadPlayPublicationPreservesNewerLibraryEdit \
            overflowRetainsNewestStereoFramesAcrossWrap batteryCheckpointFollowsUptimeAndRestartsAfterAWrite \
            restoresPreviousCoreStateIfApplyingOrWritingFails keepsBothCausesWhenCompensationFails \
            captureAlertsKeepTheOriginalDiagnosticAndDistinguishEncoderAndFinalizationFailures \
            performanceCountersSeparateUnderrunsFromOverwrittenFrames inputReplayRoundTripsCompressedRunsAndFrameDigest \
            replayAlertsDistinguishFileAndSessionFailures \
            zipImportKeepsGameIdentityAndSaveWhenReimportingRenamedContents
        ;;
    native)
        cores="$root/.build/ci/native-cores/$(uname -m)"
        ./Scripts/fetch-cores.sh --output-dir "$cores" 2>&1 | tee "$reports/native-core-setup.log"
        export HANDHELD_CORES="$cores"
        python3 Scripts/fetch-fixtures.py \
            --fixture libbet.gb --fixture dmg-acid2.gb --fixture cgb-acid2.gbc \
            --fixture conways-conquerors.gbc --fixture rtc3test.gb --fixture varooom-3d.gba \
            --fixture quina.nds --fixture 2048-3ds.3dsx --fixture minesweeper.cia --fixture 2048-switch.nro
        ./Scripts/check-native-cores.sh "$cores" 2>&1 | tee "$reports/native-cores.log"
        python3 Tests/fixture-behavior.py 2>&1 | tee "$reports/guest-behavior.log"
        filter='importedHomebrewRunsAcrossFiveInAppPlatforms|inputReplayRecreatesHomebrewAfterReopening|closePreservesBatteryWhenInputReplayDestinationDisappears|softwareWorkerKeepsEmulatingWhileTheMainThreadIsBusy'
        filter+='|zipImportHandlesStoredROMsFromAllSixPlatformsWithLooseFiles'
        filter+='|softwareWorkerPauseRetiresOldMediaAndAllowsPausedStatePreview'
        filter+='|softwareWorkerSharesTheMacCoreThreadAndReleasesAnAbandonedSession'
        filter+='|softwareWorkerReleasesTheNativeCoreWhenBatteryPreparationFails'
        filter+='|softwareWorkerRejectsIncompatibleCartridgeSavesWithoutChangingThem'
        filter+='|softwareFrameLeasesSurviveBackpressureAndCoreClose'
        filter+='|macCPURendersBothDSScreensOnLaunchAndPausedSnapshotRestore'
        filter+='|keepsCoreCallsOnOneBackgroundThreadAndOwnsCopiedMedia|macRuntimeRunsNativeCoresWhileMainActorIsBlocked'
        filter+='|macRuntimePreservesGBAFastForwardRewindAndPauseSnapshots'
        filter+='|macFrameClockRetiresInFlightAudioWhenEnteringFastForward'
        filter+='|macFrameClockReleasesAnAcceptedFrameAfterItsCoreCloses'
        filter+='|macAsyncLaunch'
        filter+='|macAsyncCloseKeepsRunLoopResponsiveAndFlushesCartridgeSaveBeforeReopening'
        filter+='|macAsyncCloseResumesTheSameGameWhenBatteryWriteFails'
        filter+='|studioStandalonePreflightPreservesActiveNativeSession'
        filter+='|slot2AdoptionFromCoordinatorKeepsBothSaveLocksUntilCommit'
        filter+='|macRuntimeStepsOnePausedFrameWithoutBlockingMainRunLoop'
        filter+='|macRuntimePausesAndResumesWhileCoreIsBlocked'
        filter+='|macRuntimeKeepsRunLoopResponsiveDuringHeldRewind|macRuntimeRewindsOnceFromPausedToolbarWithoutBlockingMainRunLoop'
        filter+='|timerInputReplayKeepsMainRunLoopResponsiveAndRetriesCanceledPlayback'
        filter+='|backgroundReplayCommandsKeepGBResponsiveAndPreservePauseAndDigest'
        filter+='|rejectedNativeReplayRestoresOriginalProgress'
        filter+='|backgroundDSReplayRestoresLiveMediaAfterUndoAndCopyFailure|cancelingDSReplayAfterDetachingRemountsLiveProgress'
        filter+='|backgroundCloseDiscardsDSReplayWithoutRemountingTheLiveProfile'
        filter+='|recordsPublicHomebrewAcrossFiveBuiltInPlatforms|recordsGIFsAcrossFiveBuiltInPlatforms'
        filter+='|gifStopFinishesAfterTheInFlightCoreFrameWithoutBlockingMainRunLoop'
        filter+='|macAsyncSnapshotSuspendsAnActiveGameAndResumesIt|macAsyncSnapshotKeepsMainActorResponsiveAndRoundTripsState'
        filter+='|macAsyncSnapshotCompletionCannotReplaceReopenedGameState'
        filter+='|macAsyncSnapshotSavesTheAcceptedPausedFrame'
        log="$reports/native-swift.log"
        swift test --jobs "$jobs" --no-parallel --filter "$filter" 2>&1 | tee "$log"
        verify_swift_tests "$log" importedHomebrewRunsAcrossFiveInAppPlatforms \
            inputReplayRecreatesHomebrewAfterReopening closePreservesBatteryWhenInputReplayDestinationDisappears \
            zipImportHandlesStoredROMsFromAllSixPlatformsWithLooseFiles \
            softwareWorkerKeepsEmulatingWhileTheMainThreadIsBusy keepsCoreCallsOnOneBackgroundThreadAndOwnsCopiedMedia \
            softwareWorkerPauseRetiresOldMediaAndAllowsPausedStatePreview \
            softwareWorkerSharesTheMacCoreThreadAndReleasesAnAbandonedSession \
            softwareWorkerReleasesTheNativeCoreWhenBatteryPreparationFails \
            softwareWorkerRejectsIncompatibleCartridgeSavesWithoutChangingThem \
            softwareFrameLeasesSurviveBackpressureAndCoreClose \
            macCPURendersBothDSScreensOnLaunchAndPausedSnapshotRestore \
            macRuntimeRunsNativeCoresWhileMainActorIsBlocked macRuntimePreservesGBAFastForwardRewindAndPauseSnapshots \
            macFrameClockRetiresInFlightAudioWhenEnteringFastForward \
            macFrameClockReleasesAnAcceptedFrameAfterItsCoreCloses \
            macAsyncLaunchKeepsRunLoopResponsiveAndSwitchesNativeCores macAsyncLaunchRecoversAfterTheCoreRejectsTheROM \
            macAsyncLaunchCancellationClosesTheUnpublishedCoreAndReleasesItsSave macAsyncLaunchPublishesTheFirst3DSFrameWithItsSession \
            macAsyncCloseKeepsRunLoopResponsiveAndFlushesCartridgeSaveBeforeReopening \
            macAsyncCloseResumesTheSameGameWhenBatteryWriteFails \
            studioStandalonePreflightPreservesActiveNativeSession \
            slot2AdoptionFromCoordinatorKeepsBothSaveLocksUntilCommit \
            macRuntimeStepsOnePausedFrameWithoutBlockingMainRunLoop \
            macRuntimePausesAndResumesWhileCoreIsBlocked \
            macRuntimeKeepsRunLoopResponsiveDuringHeldRewind macRuntimeRewindsOnceFromPausedToolbarWithoutBlockingMainRunLoop \
            timerInputReplayKeepsMainRunLoopResponsiveAndRetriesCanceledPlayback \
            backgroundReplayCommandsKeepGBResponsiveAndPreservePauseAndDigest \
            rejectedNativeReplayRestoresOriginalProgress \
            backgroundDSReplayRestoresLiveMediaAfterUndoAndCopyFailure cancelingDSReplayAfterDetachingRemountsLiveProgress \
            backgroundCloseDiscardsDSReplayWithoutRemountingTheLiveProfile \
            recordsPublicHomebrewAcrossFiveBuiltInPlatforms recordsGIFsAcrossFiveBuiltInPlatforms \
            gifStopFinishesAfterTheInFlightCoreFrameWithoutBlockingMainRunLoop \
            macAsyncSnapshotSuspendsAnActiveGameAndResumesIt macAsyncSnapshotKeepsMainActorResponsiveAndRoundTripsState \
            macAsyncSnapshotCompletionCannotReplaceReopenedGameState macAsyncSnapshotSavesTheAcceptedPausedFrame
        HANDHELD_PERF_CORE_DIR="$cores" HANDHELD_PERF_FRAMES=300 HANDHELD_PERF_WARM_UP=100 \
            ./Scripts/check-performance.sh "$reports/performance" 2>&1 | tee "$reports/native-performance.log"
        if [[ "$(uname -m)" == arm64 ]]; then
            accessory_cores="$root/Cores/$(uname -m)"
            ./Scripts/build-sameboy.sh --prepare-rgbds 2>&1 | tee "$reports/rgbds-setup.log"
            python3 Scripts/core-provenance.py ensure-variants --core sameboy --core mgba_splitscreen \
                --core mgba_cheats --core melondsds_unified \
                2>&1 | tee "$reports/accessory-core-setup.log"
            unified="$accessory_cores/melondsds_unified_libretro.dylib"
            ./Scripts/build-pocketwalker.sh 2>&1 | tee "$reports/pocketwalker-setup.log"
            python3 Tests/gba-ereader-behavior.py --core "$accessory_cores/mgba_cheats_libretro.dylib" \
                --link-core "$accessory_cores/mgba_splitscreen_libretro.dylib" 2>&1 | tee "$reports/ereader-behavior.log"
            python3 Tests/gba-ereader-behavior.py --emit "$root/.build/fixtures/ereader"
            python3 Tests/ds-infrared-behavior.py --core "$unified" 2>&1 | tee "$reports/ds-infrared-behavior.log"
            python3 Tests/ds-download-play-behavior.py "$unified" \
                2>&1 | tee "$reports/ds-download-play-behavior.log"
            python3 Tests/ds-launch-diagnostic-behavior.py --core "$unified" --stock "$cores/melondsds_libretro.dylib" \
                2>&1 | tee "$reports/ds-launch-diagnostic-behavior.log"
            python3 Tests/build-ds-download-play-fixture.py "$root/.build/fixtures/ds-download-play"
            python3 Tests/gb-printer-behavior.py --emit-only --emit-dir "$root/.build/fixtures"
            walker_fixtures="$root/.build/ds-walker-guest"
            python3 Tests/ds-walker-behavior.py --emit-rom "$walker_fixtures/DS-Walker-Link.nds"
            python3 Tests/ds-walker-h8-fixture.py --output "$walker_fixtures/accessory"
            accessory_filter='macRuntimeKeepsLinkedGBAResponsiveAndDeliversSecondPlayerInput|macRuntimeKeepsGameBoyPrinterResponsiveAndPublishesPaper'
            accessory_filter+='|macRuntimeKeepsDSLinkSeatResponsive|macRuntimeKeepsPocketWalkerCartridgeResponsive'
            accessory_filter+='|macRuntimeUsesUnifiedDSCoreForDownloadPlay'
            accessory_filter+='|unifiedMGBALaunchesEReaderAndKeepsOrdinarySnapshots|softwareWorkerRejectsEmbeddedNULCheatsAndPreservesStoredList'
            accessory_filter+='|importedDSBatteryReachesTheRunningCartridge|mGBAImportsExportsAndReopensGameBoyBatteryWithClock'
            accessory_filter+='|mGBAImportReopensAdoptedBatteryProfileUnderTheOriginalLock|mGBAImportWithDamagedRecoveryJournalRetiresTheLiveSession'
            accessory_filter+='|gbaCartridgeRTCWritesSurviveSaveExportAndColdStart|failedReopenRestoresBothSaveFilesAndEarlierBackups'
            accessory_filter+='|failedCartridgeImportPreservesNativeMemoryAndEarlierBackup'
            accessory_filter+='|softwareWorkerKeepsProgressWhenBatteryWritePreventsClosing|macBatteryCheckpointKeepsPartialLinkWriteAndNewerForegroundSave'
            accessory_filter+='|macAsyncCheatEditor|cheatEditsSurviveReopenAndStayWithTheExactROM'
            accessory_filter+='|softwareCheatSessionRollsBackNativeListWhenAtomicWriteFails|studioCableAdoptionLeavesProgressIntactWhenAGameOpensDuringItsProbe'
            accessory_filter+='|iPadMigratesDesktopClockWithSafeFirstCheckpoint'
            log="$reports/accessory-swift.log"
            HANDHELD_CORES="$accessory_cores" swift test --skip-build --no-parallel --filter "$accessory_filter" \
                2>&1 | tee "$log"
            verify_swift_tests "$log" macRuntimeKeepsLinkedGBAResponsiveAndDeliversSecondPlayerInput \
                macRuntimeKeepsGameBoyPrinterResponsiveAndPublishesPaper macRuntimeKeepsDSLinkSeatResponsive \
                macRuntimeKeepsPocketWalkerCartridgeResponsive unifiedMGBALaunchesEReaderAndKeepsOrdinarySnapshots \
                softwareWorkerRejectsEmbeddedNULCheatsAndPreservesStoredList macRuntimeUsesUnifiedDSCoreForDownloadPlay \
                importedDSBatteryReachesTheRunningCartridge mGBAImportsExportsAndReopensGameBoyBatteryWithClock \
                mGBAImportReopensAdoptedBatteryProfileUnderTheOriginalLock mGBAImportWithDamagedRecoveryJournalRetiresTheLiveSession \
                gbaCartridgeRTCWritesSurviveSaveExportAndColdStart failedReopenRestoresBothSaveFilesAndEarlierBackups \
                failedCartridgeImportPreservesNativeMemoryAndEarlierBackup \
                softwareWorkerKeepsProgressWhenBatteryWritePreventsClosing macBatteryCheckpointKeepsPartialLinkWriteAndNewerForegroundSave \
                macAsyncCheatEditorYieldsAndRejectsRetiredSession macAsyncCheatEditorRollsBackNativeListWhenAtomicWriteFails \
                cheatEditsSurviveReopenAndStayWithTheExactROM softwareCheatSessionRollsBackNativeListWhenAtomicWriteFails \
                studioCableAdoptionLeavesProgressIntactWhenAGameOpensDuringItsProbe iPadMigratesDesktopClockWithSafeFirstCheckpoint

            python3 Tests/ds-rtc-behavior.py --cores "$accessory_cores" --core software --core opengl \
                --verify-brightness-reset --output "$root/.build/ci/ds-brightness" \
                2>&1 | tee "$reports/unified-ds-brightness.log"
            python3 Tests/slot2-behavior.py --stock "$cores/melondsds_libretro.dylib" \
                --software-core "$unified" --opengl "$unified" \
                2>&1 | tee "$reports/unified-ds-slot2.log"
            log="$reports/unified-ds-swift.log"
            HANDHELD_CORES="$accessory_cores" swift test --skip-build --no-parallel \
                --filter 'inputReplayRecreatesHighResolutionDSAfterReopening|attachedGbaSaveUsesAWorkingCopyAcrossLibraryRestarts|sharedBatteryWriterKeepsIPadRTCInItsSeparateFile' \
                2>&1 | tee "$log"
            verify_swift_tests "$log" inputReplayRecreatesHighResolutionDSAfterReopening \
                attachedGbaSaveUsesAWorkingCopyAcrossLibraryRestarts sharedBatteryWriterKeepsIPadRTCInItsSeparateFile
        fi
        ;;
    native-history)
        verify_native_history
        ;;
    ipad)
        fixture_cache="$root/.build/ci/ipad-fixtures"
        ipad_fixtures=(dmg-acid2.gb conways-conquerors.gbc varooom-3d.gba quina.nds)
        fixture_arguments=()
        for fixture in "${ipad_fixtures[@]}"; do fixture_arguments+=(--fixture "$fixture"); done
        python3 Scripts/fetch-fixtures.py --output "$fixture_cache" "${fixture_arguments[@]}"
        ipad_report="$(mktemp -d "$reports/ipad.XXXXXX")"
        device="${HANDHELD_CI_IPAD_UDID:-}"
        derived_data="${HANDHELD_CI_IPAD_DERIVED_DATA:-$root/.build/ci/iPadDerivedData}"
        # The simulator runner opens these files itself. Keep its copy outside protected workspace folders.
        fixtures="$(mktemp -d "${TMPDIR:-/tmp}/handheld-ipad-fixtures.XXXXXX")"
        created_device=""
        record_ipad_storage() {
            python3 Scripts/check-ipad-ci-storage.py --project "$root" --report "$ipad_report/storage.json" \
                --phase "$1" --device "$device" --derived-data "$derived_data" --fixtures "$fixtures"
        }
        cleanup_ipad() {
            local status=$? cleanup_status=0
            trap - EXIT
            # Record storage even after a failed test, while the simulator and temporary copies still exist.
            if [[ -n "$device" ]]; then
                record_ipad_storage before-cleanup || cleanup_status=$?
            fi
            if [[ -n "$created_device" ]]; then
                xcrun simctl delete "$created_device" || cleanup_status=1
            fi
            rm -r -- "$fixtures" || cleanup_status=1
            if (( status == 0 )); then status=$cleanup_status; fi
            exit "$status"
        }
        trap cleanup_ipad EXIT
        for fixture in "${ipad_fixtures[@]}"; do
            install -m 644 "$fixture_cache/$fixture" "$fixtures/$fixture"
        done
        if [[ -z "$device" ]]; then
            runtime="${HANDHELD_CI_IPAD_RUNTIME_ID:-com.apple.CoreSimulator.SimRuntime.iOS-18-5}"
            created_device="$(xcrun simctl create 'Handheld Studio CI iPad' com.apple.CoreSimulator.SimDeviceType.iPad-A16 "$runtime")"
            device="$created_device"
        fi
        xcrun simctl bootstatus "$device" -b
        record_ipad_storage before-tests
        export TEST_RUNNER_HANDHELD_IPAD_FIXTURES="$fixtures"
        TEST_RUNNER_HANDHELD_IPAD_SIMULATOR_DATA="$(xcrun simctl getenv "$device" CFFIXED_USER_HOME)"
        export TEST_RUNNER_HANDHELD_IPAD_SIMULATOR_DATA
        if [[ "${HANDHELD_VERIFY_EXISTING_SAVES:-0}" == 1 ]]; then
            export TEST_RUNNER_HANDHELD_VERIFY_EXISTING_SAVES=1
        fi
        result="$ipad_report/Tests.xcresult"
        xcodebuild test -project HandheldStudio-iPad.xcodeproj -scheme HandheldStudio-iPad \
            -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO -jobs "$jobs" \
            -only-testing:HandheldStudioIPadUITests/IPadTransferTests \
            -derivedDataPath "$derived_data" -resultBundlePath "$result" \
            2>&1 | tee "$ipad_report/xcodebuild.log"
        installed_app="$(xcrun simctl get_app_container "$device" io.github.rongqsun94.HandheldStudio.iPad app)"
        xcrun swift "$root/Tests/verify-ds-launch-alerts.swift" "$installed_app" \
            2>&1 | tee "$ipad_report/ds-launch-alerts.log"
        if [[ "${TEST_RUNNER_HANDHELD_VERIFY_EXISTING_SAVES:-0}" == 1 ]]; then
            if [[ "$(grep -c 'Restored existing iPad quick save for ' "$ipad_report/xcodebuild.log")" -ne "${#ipad_fixtures[@]}" ]]; then
                printf 'The iPad regression did not restore every seeded quick save. See %s.\n' "$ipad_report/xcodebuild.log" >&2
                exit 1
            fi
        fi
        xcrun xcresulttool get test-results summary --path "$result" > "$ipad_report/summary.json"
        python3 - "$ipad_report/summary.json" <<'PY'
import json
from pathlib import Path
import sys

summary = json.loads(Path(sys.argv[1]).read_text())
passed = summary["passedTests"]
skipped = summary["skippedTests"]
failed = summary["failedTests"]
if passed < 2 or passed != summary["totalTestCount"] or skipped or failed:
    sys.exit(f"Expected UI tests to execute without failures or skips; got {passed} passed, {skipped} skipped, {failed} failed.")
print(f"Confirmed {passed} passing UI test(s), none skipped.")
PY
        exit 0
        ;;
    *)
        printf 'Usage: %s {fast|native|native-history|ipad}\n' "$0" >&2
        exit 2
        ;;
esac

project_kib="$(du -sk "$root" | cut -f1)"
printf 'Project and build outputs: %s KiB\n' "$project_kib"
if (( project_kib > 39062500 )); then
    printf 'Project and build outputs exceed the 40 GB limit.\n' >&2
    exit 1
fi
