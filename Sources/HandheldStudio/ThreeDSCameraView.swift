import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ThreeDSCameraSheet: View {
    @ObservedObject var runtime: Runtime
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var errorMessage: String?
    @State private var loadingImage = false
    @State private var presentedSessionID: UUID?
    @State private var latestAction: UUID?

    init(runtime: Runtime) {
        self.runtime = runtime
        _presentedSessionID = State(initialValue: runtime.snapshotSessionIdentity)
    }

    private var hasPresentedCameraSession: Bool {
        presentedSessionID != nil && runtime.snapshotSessionIdentity == presentedSessionID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("3DS 相机").font(.title2.weight(.semibold))
            Text(runtime.threeDSLiveCameraActive ? "关闭面板后，相机会继续为当前游戏提供画面。" : "选择图片扫描二维码，或开启 Mac 相机使用实时画面。")
                .foregroundStyle(.secondary)
            Group {
                if runtime.threeDSLiveCameraActive {
                    LiveCameraPreview(preview: runtime.threeDSCameraPreview)
                } else if let image = runtime.threeDSCameraImage {
                    Image(decorative: image.preview, scale: 1)
                        .resizable().interpolation(.none).scaledToFit()
                        .accessibilityLabel("相机预览")
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "camera").font(.title2)
                        Text("选择二维码或图片")
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(StudioTheme.background)
                }
            }
            .frame(width: 400, height: 300)
            .clipShape(.rect(cornerRadius: 7))
            if let image = runtime.threeDSCameraImage {
                HStack {
                    Text(image.name).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("取景", selection: Binding(get: { image.framing }, set: { framing in
                        changeImage { try image.framed(framing) }
                    })) {
                        ForEach(ThreeDSCameraFraming.allCases) { option in Text(option.title).tag(option) }
                    }
                    .fixedSize()
                    .disabled(loadingImage)
                }
            }
            if let message = errorMessage ?? runtime.threeDSLiveCameraError {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(runtime.threeDSCameraImage == nil ? "选择图片…" : "更换图片…") { importing = true }
                    .disabled(loadingImage || importing)
                if runtime.threeDSCameraImage != nil {
                    Button("清除图片") { changeImage { nil } }.disabled(loadingImage)
                }
                Button(runtime.threeDSLiveCameraActive || runtime.threeDSLiveCameraStarting ? "关闭 Mac 相机" : "开启 Mac 相机") {
                    if runtime.threeDSLiveCameraActive || runtime.threeDSLiveCameraStarting {
                        attempt { try await runtime.stopThreeDSLiveCameraInBackground(sessionID: $0) }
                    } else {
                        attempt { try await runtime.startThreeDSLiveCamera(sessionID: $0) }
                    }
                }
                .disabled(loadingImage)
                if loadingImage { ProgressView().controlSize(.small).accessibilityLabel("正在更新相机图片") }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding(23)
        .frame(width: 446)
        .opacity(hasPresentedCameraSession ? 1 : 0)
        .accessibilityHidden(!hasPresentedCameraSession)
        .allowsHitTesting(hasPresentedCameraSession)
        .onChange(of: runtime.snapshotSessionIdentity) { _, _ in
            if !hasPresentedCameraSession { dismiss() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                changeImage { try ThreeDSCameraImage.read(url) }
            } catch {
                if hasPresentedCameraSession { errorMessage = error.localizedDescription }
            }
        }
    }

    private func changeImage(_ prepare: @escaping @Sendable () throws -> ThreeDSCameraImage?) {
        guard !loadingImage, hasPresentedCameraSession else { return }
        loadingImage = true
        attempt { sessionID in
            defer { loadingImage = false }
            try await runtime.setThreeDSCameraImageInBackground(sessionID: sessionID, prepare: prepare)
        }
    }

    private func attempt(_ action: @escaping @MainActor (UUID) async throws -> Void) {
        guard hasPresentedCameraSession, let sessionID = presentedSessionID else { return }
        let id = UUID()
        latestAction = id
        errorMessage = nil
        Task {
            do { try await action(sessionID) }
            catch is CancellationError { }
            catch {
                if latestAction == id, hasPresentedCameraSession { errorMessage = error.localizedDescription }
            }
        }
    }
}

private struct LiveCameraPreview: View {
    @ObservedObject var preview: ThreeDSCameraPreview

    var body: some View {
        if let image = preview.image {
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                .accessibilityLabel("Mac 相机预览")
        } else {
            ProgressView("等待相机画面…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(StudioTheme.background)
        }
    }
}
