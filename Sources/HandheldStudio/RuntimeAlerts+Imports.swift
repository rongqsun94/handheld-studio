import Foundation
import ModernPlatforms
import ROMCatalog

extension RuntimeAlerts {
    static func message(for issue: SwitchUpdateValidation.Issue) -> String {
        switch issue {
        case .wrongBaseTitle:
            return String(localized: "runtime.switchUpdate.wrongBaseTitle",
                          defaultValue: "填写的 Title ID 与游戏本体不符。请核对本体编号。", table: "RuntimeAlerts")
        case .baseGame:
            return String(localized: "runtime.switchUpdate.baseGame",
                          defaultValue: "此文件是游戏本体。请选择这个游戏的更新包。", table: "RuntimeAlerts")
        case .addOnOnly:
            return String(localized: "runtime.switchUpdate.addOnOnly",
                          defaultValue: "此文件只包含 DLC。请通过「管理 Switch DLC」导入。", table: "RuntimeAlerts")
        case .wrongUpdateTitle:
            return String(localized: "runtime.switchUpdate.wrongUpdateTitle",
                          defaultValue: "此更新包属于其他游戏。请选择与当前本体 Title ID 匹配的更新。", table: "RuntimeAlerts")
        case .missingUpdate:
            return String(localized: "runtime.switchUpdate.missingUpdate",
                          defaultValue: "此文件没有可识别的游戏更新。请选择这个游戏的更新包。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: SwitchCompressedArchive.Issue) -> String {
        switch issue {
        case .unsupportedFormat:
            return String(localized: "runtime.switchCompression.unsupportedFormat",
                          defaultValue: "请选择 NSZ 或 XCZ，并输出为对应的 NSP 或 XCI。", table: "RuntimeAlerts")
        case .invalidLayout:
            return String(localized: "runtime.switchCompression.invalidLayout",
                          defaultValue: "压缩备份的文件目录或卡带分区无效。", table: "RuntimeAlerts")
        case .exceedsLimit:
            return String(localized: "runtime.switchCompression.exceedsLimit",
                          defaultValue: "解包后的 Switch 备份超出可用大小。", table: "RuntimeAlerts")
        case .sourceChanged:
            return String(localized: "runtime.switchCompression.sourceChanged",
                          defaultValue: "读取期间 Switch 压缩备份发生变化。", table: "RuntimeAlerts")
        case .destinationExists:
            return String(localized: "runtime.switchCompression.destinationExists",
                          defaultValue: "解包目标已存在。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: SwitchCompressedArchive.NCZIssue) -> String {
        switch issue {
        case .invalidHeader:
            return String(localized: "runtime.switchNCZ.invalidHeader",
                          defaultValue: "Switch 压缩备份中的 NCZ 文件头无效。", table: "RuntimeAlerts")
        case .invalidSections:
            return String(localized: "runtime.switchNCZ.invalidSections",
                          defaultValue: "NCZ 的数据区间重叠、缺失或超出范围。", table: "RuntimeAlerts")
        case .unsupportedEncryption:
            return String(localized: "runtime.switchNCZ.unsupportedEncryption",
                          defaultValue: "NCZ 使用当前版本无法还原的加密类型。", table: "RuntimeAlerts")
        case .invalidBlocks:
            return String(localized: "runtime.switchNCZ.invalidBlocks",
                          defaultValue: "NCZ 的压缩分块表无效。", table: "RuntimeAlerts")
        case .invalidStream:
            return String(localized: "runtime.switchNCZ.invalidStream",
                          defaultValue: "NCZ 的压缩数据损坏或展开尺寸不符。", table: "RuntimeAlerts")
        case .truncated:
            return String(localized: "runtime.switchNCZ.truncated",
                          defaultValue: "NCZ 的数据未完整写入。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: SwitchContainerInspection.Issue) -> String {
        switch issue {
        case .invalidHeader:
            return String(localized: "runtime.switchContainer.invalidHeader",
                          defaultValue: "Switch 游戏包或卡带备份的文件头无效。", table: "RuntimeAlerts")
        case .truncated:
            return String(localized: "runtime.switchContainer.truncated",
                          defaultValue: "Switch 游戏包或卡带备份不完整。", table: "RuntimeAlerts")
        case .invalidFileTable:
            return String(localized: "runtime.switchContainer.invalidFileTable",
                          defaultValue: "Switch 游戏包或卡带备份的文件表无效。", table: "RuntimeAlerts")
        case .tableTooLarge:
            return String(localized: "runtime.switchContainer.tableTooLarge",
                          defaultValue: "Switch 游戏包或卡带备份的文件表超出大小限制。", table: "RuntimeAlerts")
        case .missingSecurePartition:
            return String(localized: "runtime.switchContainer.missingSecurePartition",
                          defaultValue: "Switch 卡带备份缺少安全分区。", table: "RuntimeAlerts")
        case .emptyContent:
            return String(localized: "runtime.switchContainer.emptyContent",
                          defaultValue: "Switch 游戏包或卡带备份中没有可用的游戏内容。", table: "RuntimeAlerts")
        case .unreadable:
            return String(localized: "runtime.switchContainer.unreadable",
                          defaultValue: "无法读取此 Switch 游戏包或卡带备份。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: SwitchSplitBackup.Issue) -> String {
        switch issue {
        case .missing(let filename):
            return String(localized: "runtime.switchSplit.missing",
                          defaultValue: "缺少游戏分卷「\(filename)」。请将同组分卷放在一起。", table: "RuntimeAlerts")
        case .duplicate(let filename):
            return String(localized: "runtime.switchSplit.duplicate",
                          defaultValue: "有两个游戏分卷使用同一个编号（包括「\(filename)」）。", table: "RuntimeAlerts")
        case .invalidPart(let filename):
            return String(localized: "runtime.switchSplit.invalidPart",
                          defaultValue: "游戏分卷「\(filename)」的编号、文件类型或大小无效。", table: "RuntimeAlerts")
        case .tooLarge:
            return String(localized: "runtime.switchSplit.tooLarge",
                          defaultValue: "游戏分卷的总大小超过可合并范围。", table: "RuntimeAlerts")
        }
    }

    static func message(for issue: ROMArchiveImport.Issue) -> String {
        switch issue {
        case .archive(let kind, let filename, let underlying):
            let detail = message(for: underlying)
            switch kind {
            case .zip:
                return String(localized: "runtime.archiveImport.zip",
                              defaultValue: "无法导入ZIP 压缩包「\(filename)」。\(detail)", table: "RuntimeAlerts")
            case .switchCompressed:
                return String(localized: "runtime.archiveImport.switchCompressed",
                              defaultValue: "无法导入Switch 压缩备份「\(filename)」。\(detail)", table: "RuntimeAlerts")
            case .switchSplit:
                return String(localized: "runtime.archiveImport.switchSplit",
                              defaultValue: "无法导入Switch 分卷「\(filename)」。\(detail)", table: "RuntimeAlerts")
            }
        case .invalidCompressedFilename:
            return String(localized: "runtime.archiveImport.invalidCompressedFilename",
                          defaultValue: "压缩备份的文件名无效。", table: "RuntimeAlerts")
        case .invalidExpandedSwitchArchive:
            return String(localized: "runtime.archiveImport.invalidExpandedSwitchArchive",
                          defaultValue: "还原后的 Switch 游戏文件不完整或格式无效。", table: "RuntimeAlerts")
        case .insufficientSplitStorage(let filename):
            return String(localized: "runtime.archiveImport.insufficientSplitStorage",
                          defaultValue: "可用存储空间不足，无法合并「\(filename)」。", table: "RuntimeAlerts")
        case .invalidSplitFilename:
            return String(localized: "runtime.archiveImport.invalidSplitFilename",
                          defaultValue: "分卷备份的文件名无效。", table: "RuntimeAlerts")
        case .invalidAssembledSwitchArchive:
            return String(localized: "runtime.archiveImport.invalidAssembledSwitchArchive",
                          defaultValue: "合并后的游戏文件不完整或格式无效，请检查所有分卷是否来自同一次备份。", table: "RuntimeAlerts")
        case .splitPartChanged(let filename):
            return String(localized: "runtime.archiveImport.splitPartChanged",
                          defaultValue: "分卷「\(filename)」大小无效或在合并期间发生变化。", table: "RuntimeAlerts")
        case .nonLocalZIP:
            return String(localized: "runtime.archiveImport.nonLocalZIP",
                          defaultValue: "请选择本地 ZIP 文件。", table: "RuntimeAlerts")
        case .invalidZIPFileType:
            return String(localized: "runtime.archiveImport.invalidZIPFileType",
                          defaultValue: "请选择普通 ZIP 文件。", table: "RuntimeAlerts")
        case .unreadableZIP(nil):
            return String(localized: "runtime.archiveImport.unreadableZIP",
                          defaultValue: "ZIP 文件损坏或无法读取。", table: "RuntimeAlerts")
        case .unreadableZIP(let detail?):
            return String(localized: "runtime.archiveImport.unreadableZIPWithDetail",
                          defaultValue: "ZIP 文件无法读取（\(detail)）。", table: "RuntimeAlerts")
        case .encryptedZIPEntry(let filename):
            return String(localized: "runtime.archiveImport.encryptedZIPEntry",
                          defaultValue: "ZIP 内的游戏文件「\(filename)」需要密码。", table: "RuntimeAlerts")
        case .invalidZIPEntrySize(let filename):
            return String(localized: "runtime.archiveImport.invalidZIPEntrySize",
                          defaultValue: "ZIP 内的游戏文件「\(filename)」大小无效。", table: "RuntimeAlerts")
        case .insufficientZIPStorage(let filename):
            return String(localized: "runtime.archiveImport.insufficientZIPStorage",
                          defaultValue: "可用存储空间不足，无法导入「\(filename)」。", table: "RuntimeAlerts")
        case .unrecognizedZIPEntry(let filename):
            return String(localized: "runtime.archiveImport.unrecognizedZIPEntry",
                          defaultValue: "无法识别 ZIP 内的游戏文件「\(filename)」。", table: "RuntimeAlerts")
        case .noSupportedZIPEntries:
            return String(localized: "runtime.archiveImport.noSupportedZIPEntries",
                          defaultValue: "压缩包里没有支持的游戏文件。", table: "RuntimeAlerts")
        case .oversizedZIPEntry:
            return String(localized: "runtime.archiveImport.oversizedZIPEntry",
                          defaultValue: "ZIP 条目的实际大小超出了记录的大小。", table: "RuntimeAlerts")
        case .incompleteZIPEntry:
            return String(localized: "runtime.archiveImport.incompleteZIPEntry",
                          defaultValue: "ZIP 条目不完整，解压大小与记录不一致。", table: "RuntimeAlerts")
        case .changedLocalCopy:
            return String(localized: "runtime.archiveImport.changedLocalCopy",
                          defaultValue: "同一游戏的本机副本已修改或损坏。", table: "RuntimeAlerts")
        case .invalidImportDirectory:
            return String(localized: "runtime.archiveImport.invalidImportDirectory",
                          defaultValue: "本机游戏目录无效。", table: "RuntimeAlerts")
        }
    }
}
