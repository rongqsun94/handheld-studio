import Foundation

public enum LANTransferBrowserMessage: Sendable {
    case uploadFailure(LANTransferUploadError)
    case title, heading, introduction, chooseFiles, submit, progress, fileLimit, results
    case missingToken, importing, uploadFailed, connectionLost, uploading, emptyFile, fileTooLarge, added, summary
}

enum LANTransferPage {
    struct Localization: Sendable {
        let language: String
        let message: @Sendable (LANTransferBrowserMessage) -> String

        func errorBody(for failure: LANTransferUploadError) -> Data {
            (try? JSONEncoder().encode(["error": message(.uploadFailure(failure))])) ?? Data()
        }
    }

    static func html(nonce: String, localization: Localization) -> String {
        let label = { (message: LANTransferBrowserMessage) in escapedHTML(localization.message(message)) }
        let scriptMessages = [
            "missingToken": localization.message(.missingToken),
            "importing": localization.message(.importing),
            "uploadFailed": localization.message(.uploadFailed),
            "connectionLost": localization.message(.connectionLost),
            "uploading": localization.message(.uploading),
            "emptyFile": localization.message(.emptyFile),
            "fileTooLarge": localization.message(.fileTooLarge),
            "added": localization.message(.added),
            "summary": localization.message(.summary),
        ]
        let scriptCopy = (try? JSONEncoder().encode(scriptMessages)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        // An HTML parser can close a script element before JavaScript parses its strings.
        let safeScriptCopy = scriptCopy.replacingOccurrences(of: "<", with: "\\u003C")
        return #"""
        <!doctype html>
        <html lang="\#(escapedHTML(localization.language))">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\#(label(.title))</title>
          <style>
            :root { color-scheme: light dark; font: 16px/1.55 system-ui, sans-serif; }
            body { margin: 0; padding: 7vh 1.25rem; background: #f0f3f8; color: #182539; }
            main { box-sizing: border-box; width: min(100%, 34rem); margin: auto; padding: clamp(1.25rem, 5vw, 2.5rem);
              background: #fff; border-radius: 1.1rem; border: 1px solid #dadfe9; }
            h1 { margin: 0 0 .6rem; font-size: clamp(1.7rem, 5vw, 2.3rem); letter-spacing: -.025em; }
            p { margin: 0 0 1.2rem; }
            input, progress, button { box-sizing: border-box; width: 100%; font: inherit; }
            input { padding: .7rem; border: 1px solid #a5aec0; border-radius: .6rem; }
            input::file-selector-button { margin-right: .6rem; font: inherit; }
            button { margin-top: .9rem; padding: .7rem; border: 0; border-radius: .6rem; background: #3054ca;
              color: white; font-weight: 650; }
            button:disabled { opacity: .55; }
            progress { margin-top: .9rem; accent-color: #3054ca; }
            output { display: block; margin-top: .6rem; }
            ul { padding: 0; margin: 1rem 0 0; list-style: none; }
            li { padding: .65rem 0; border-top: 1px solid #dadfe9; overflow-wrap: anywhere; }
            @media (prefers-color-scheme: dark) {
              body { background: #121722; color: #edf2fb; }
              main { background: #1e2635; }
              main, li, input { border-color: #54647b; }
              button { background: #3759c4; }
            }
          </style>
        </head>
        <body>
          <main>
            <h1>\#(label(.heading))</h1>
            <p>\#(label(.introduction))</p>
            <form>
              <input type="file" accept=".gb,.gbc,.gba,.nds" multiple aria-label="\#(label(.chooseFiles))">
              <button type="submit" disabled>\#(label(.submit))</button>
            </form>
            <progress max="1" value="0" hidden aria-label="\#(label(.progress))"></progress>
            <output role="status">\#(label(.fileLimit))</output>
            <ul aria-label="\#(label(.results))" aria-live="polite"></ul>
          </main>
          <script nonce="\#(nonce)">
            const form = document.querySelector('form');
            const picker = form.querySelector('input');
            const button = form.querySelector('button');
            const status = document.querySelector('output');
            const progress = document.querySelector('progress');
            const results = document.querySelector('ul');
            const token = location.hash.slice(1);
            const hasToken = /^[0-9a-f-]{36}$/.test(token);
            const maxFileSize = 512 * 1024 * 1024;
            const text = \#(safeScriptCopy);
            const format = (template, values) => template.replace(/\{([a-z]+)\}/g, (match, key) => values[key] ?? match);

            if (!hasToken) {
              picker.disabled = true;
              status.textContent = text.missingToken;
            }
            picker.addEventListener('change', () => {
              button.disabled = !hasToken || picker.files.length === 0;
            });

            function upload(file) {
              return new Promise((resolve, reject) => {
                const request = new XMLHttpRequest();
                request.open('POST', '/upload');
                request.responseType = 'json';
                request.setRequestHeader('Content-Type', 'application/octet-stream');
                request.setRequestHeader('X-Handheld-Token', token);
                request.setRequestHeader('X-Handheld-Filename', encodeURIComponent(file.name));
                request.upload.onprogress = event => {
                  if (event.lengthComputable) progress.value = event.loaded / event.total;
                };
                request.upload.onload = () => { status.textContent = text.importing; };
                request.onload = () => {
                  if (request.status === 201 && request.response?.title && request.response?.platform) {
                    resolve(request.response);
                  } else {
                    reject(new Error(request.response?.error || text.uploadFailed));
                  }
                };
                request.onerror = () => reject(new Error(text.connectionLost));
                request.send(file);
              });
            }

            form.addEventListener('submit', async event => {
              event.preventDefault();
              const files = Array.from(picker.files);
              if (!hasToken || files.length === 0) return;
              picker.disabled = true;
              button.disabled = true;
              results.replaceChildren();
              let imported = 0;

              for (const [index, file] of files.entries()) {
                const item = document.createElement('li');
                progress.hidden = false;
                progress.value = 0;
                status.textContent = format(text.uploading, { index: index + 1, total: files.length, filename: file.name });
                try {
                  if (file.size === 0) throw new Error(text.emptyFile);
                  if (file.size > maxFileSize) throw new Error(text.fileTooLarge);
                  const result = await upload(file);
                  item.textContent = format(text.added, result);
                  imported++;
                } catch (error) {
                  item.textContent = `${file.name} · ${error.message}`;
                }
                results.append(item);
              }

              status.textContent = format(text.summary, { imported, total: files.length });
              progress.hidden = true;
              picker.value = '';
              picker.disabled = false;
            });
          </script>
        </body>
        </html>
        """#
    }

    private static func escapedHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func defaultMessage(for message: LANTransferBrowserMessage) -> String {
        switch message {
        case .uploadFailure(let failure):
            switch failure {
            case .badRequest: "上传请求无效。"
            case .headersTooLarge: "上传信息过长。"
            case .notFound: "页面不存在。"
            case .forbidden: "上传链接无效。请在 App 中复制完整链接。"
            case .unsupported: "请选择 GB、GBC、GBA 或 NDS 游戏文件。"
            case .fileTooLarge: "单个文件最大 512 MB。"
            case .expectation: "浏览器的上传请求不受支持。"
            case .storage: "无法写入文件，请检查设备的可用空间。"
            case .importFailed: "App 无法导入此游戏。请确认文件完整，且属于受支持的平台。"
            }
        case .title: "Handheld Studio · 上传游戏"
        case .heading: "上传游戏"
        case .introduction: "Handheld Studio 会把游戏按平台加入游戏库。可同时选择多个 GB、GBC、GBA 或 NDS 文件。"
        case .chooseFiles: "选择游戏文件"
        case .submit: "上传到 Handheld Studio"
        case .progress: "当前文件上传进度"
        case .fileLimit: "单个文件最大 512 MB。"
        case .results: "上传结果"
        case .missingToken: "请从 Handheld Studio 复制完整的上传链接。"
        case .importing: "正在识别并加入游戏库…"
        case .uploadFailed: "上传失败，请重试。"
        case .connectionLost: "连接中断。请在 App 中确认上传仍处于开启状态。"
        case .uploading: "{index}/{total} 正在上传 {filename}"
        case .emptyFile: "这是一个空文件。"
        case .fileTooLarge: "文件超过 512 MB。"
        case .added: "{title} · {platform} · 已加入游戏库"
        case .summary: "已导入 {imported}/{total} 个文件。"
        }
    }
}
