enum LANTransferPage {
    static func html(nonce: String) -> String {
        #"""
        <!doctype html>
        <html lang="zh-Hans">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>Handheld Studio · 上传游戏</title>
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
            <h1>上传游戏</h1>
            <p>Handheld Studio 会把游戏按平台加入游戏库。可同时选择多个 GB、GBC、GBA 或 NDS 文件。</p>
            <form>
              <input type="file" accept=".gb,.gbc,.gba,.nds" multiple aria-label="选择游戏文件">
              <button type="submit" disabled>上传到 Handheld Studio</button>
            </form>
            <progress max="1" value="0" hidden aria-label="当前文件上传进度"></progress>
            <output role="status">单个文件最大 512 MB。</output>
            <ul aria-label="上传结果" aria-live="polite"></ul>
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

            if (!hasToken) {
              picker.disabled = true;
              status.textContent = '请从 Handheld Studio 复制完整的上传链接。';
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
                request.upload.onload = () => { status.textContent = '正在识别并加入游戏库…'; };
                request.onload = () => {
                  if (request.status === 201 && request.response?.title && request.response?.platform) {
                    resolve(request.response);
                  } else {
                    reject(new Error(request.response?.error || '上传失败，请重试。'));
                  }
                };
                request.onerror = () => reject(new Error('连接中断。请在 App 中确认上传仍处于开启状态。'));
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
                status.textContent = `${index + 1}/${files.length} 正在上传 ${file.name}`;
                try {
                  if (file.size === 0) throw new Error('这是一个空文件。');
                  if (file.size > maxFileSize) throw new Error('文件超过 512 MB。');
                  const result = await upload(file);
                  item.textContent = `${result.title} · ${result.platform} · 已加入游戏库`;
                  imported++;
                } catch (error) {
                  item.textContent = `${file.name} · ${error.message}`;
                }
                results.append(item);
              }

              status.textContent = `已导入 ${imported}/${files.length} 个文件。`;
              progress.hidden = true;
              picker.value = '';
              picker.disabled = false;
            });
          </script>
        </body>
        </html>
        """#
    }
}
