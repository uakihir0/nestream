import NestreamCore
import SwiftUI
import WebKit

/// Plays the camera live with go2rtc's player over MSE (H.264 is decoded by the system).
struct LiveVideoView: NSViewRepresentable {
    let ports: Go2RTC.Ports
    /// Called with `true` once video frames are showing, and `false` when playback stalls.
    let onPlaying: @MainActor (Bool) -> Void
    /// Receives player errors for the preview log.
    let onLog: @MainActor (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPlaying: onPlaying, onLog: onLog) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(context.coordinator, name: "playback")
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.errorForwarding, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(Self.page, baseURL: ports.webURL)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onPlaying = onPlaying
        context.coordinator.onLog = onLog
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        // ページを破棄して go2rtc への WebSocket を確実に閉じる。
        webView.loadHTMLString("", baseURL: nil)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "playback")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var onPlaying: @MainActor (Bool) -> Void
        var onLog: @MainActor (String) -> Void

        init(onPlaying: @escaping @MainActor (Bool) -> Void, onLog: @escaping @MainActor (String) -> Void) {
            self.onPlaying = onPlaying
            self.onLog = onLog
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body as? String ?? ""
            MainActor.assumeIsolated {
                switch body {
                case "playing": onPlaying(true)
                case "stalled": onPlaying(false)
                default: onLog(body)
                }
            }
        }
    }

    /// Sends script errors and player warnings to the app.
    private static let errorForwarding = """
    (() => {
        const post = text => window.webkit.messageHandlers.playback.postMessage(String(text).slice(0, 500));
        window.addEventListener('error', e => post(`error: ${e.message} (${e.filename}:${e.lineno})`));
        window.addEventListener('unhandledrejection', e => post(`error: ${e.reason}`));
        for (const level of ['warn', 'error']) {
            const original = console[level];
            console[level] = (...args) => {
                post(`${level}: ` + args.map(a => {
                    try { return typeof a === 'string' ? a : JSON.stringify(a); } catch { return String(a); }
                }).join(' '));
                original.apply(console, args);
            };
        }
    })();
    """

    /// Loaded with go2rtc as the base URL, so the player script and WebSocket are same-origin.
    private static let page = """
    <!doctype html>
    <html>
    <head>
    <meta charset="utf-8">
    <style>
    html, body { margin: 0; height: 100%; background: transparent; overflow: hidden; }
    live-view { position: fixed; inset: 0; }
    live-view video { object-fit: cover; background: transparent; }
    </style>
    </head>
    <body>
    <script type="module">
    import {VideoRTC} from './video-rtc.js';

    class LiveView extends VideoRTC {
        oninit() {
            super.oninit();
            const video = this.video;
            video.controls = false;
            video.muted = true;
            const post = state => window.webkit.messageHandlers.playback.postMessage(state);
            video.addEventListener('playing', () => post('playing'));
            for (const name of ['waiting', 'emptied', 'error']) {
                video.addEventListener(name, () => post('stalled'));
            }
        }
    }
    customElements.define('live-view', LiveView);

    const view = document.createElement('live-view');
    view.mode = 'mse';
    view.media = 'video';
    view.background = true;
    view.visibilityCheck = false;
    document.body.append(view);
    view.src = new URL('api/ws?src=\(Go2RTC.liveStreamName)', location.href);
    </script>
    </body>
    </html>
    """
}
