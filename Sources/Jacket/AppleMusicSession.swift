import AppKit
import JacketCore
import SwiftUI
import WebKit

// MARK: - Model

/// What the Apple Music web player is playing right now, mirrored out of the
/// page through the injected bridge. The web app publishes this through
/// `navigator.mediaSession`, which is exactly what macOS' own Now Playing
/// widget reads.
struct WebTrack: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var artworkURL: URL?
    var isPreview = false

    var identity: String { "\(title)\u{1}\(artist)\u{1}\(album)" }
    var isEmpty: Bool { title.isEmpty && artist.isEmpty }
}

// MARK: - JavaScript bridge

enum AppleMusicBridge {
    /// Injected at `documentEnd` and again after every navigation.
    ///
    /// Two jobs:
    /// 1. Remove the web player's own transport / promo chrome, so Jacket's
    ///    bottom bar is the only transport on screen.
    /// 2. Mirror playback (title, artist, artwork, position, rate) back to the
    ///    app and expose `window.__jacket(...)` for remote control.
    static let script = #"""
    (function () {
      if (window.__jacketBridgeReady) {
        try { window.__jacket && window.__jacket('state'); } catch (e) {}
        return;
      }
      window.__jacketBridgeReady = true;

      var HANDLER = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.jacket;
      function post(obj) {
        try { HANDLER && HANDLER.postMessage(obj); } catch (e) {}
      }

      function mediaElements() {
        return Array.prototype.slice.call(document.querySelectorAll('audio,video'));
      }
      function currentMedia() {
        var list = mediaElements();
        for (var i = 0; i < list.length; i++) {
          if (!list[i].paused) return list[i];
        }
        return list.length ? list[list.length - 1] : null;
      }
      function metadata() {
        var session = navigator.mediaSession;
        return session && session.metadata ? session.metadata : null;
      }
      function artworkURL(md) {
        if (!md || !md.artwork || !md.artwork.length) return '';
        var best = md.artwork[md.artwork.length - 1];
        return best && best.src ? best.src : '';
      }

      function snapshot() {
        var a = currentMedia();
        var md = metadata();
        return {
          title: md ? (md.title || '') : '',
          artist: md ? (md.artist || '') : '',
          album: md ? (md.album || '') : '',
          artwork: artworkURL(md),
          playing: a ? !a.paused : false,
          position: a && isFinite(a.currentTime) ? a.currentTime : 0,
          duration: a && isFinite(a.duration) ? a.duration : 0,
          src: a ? (a.currentSrc || a.src || '') : '',
          pageURL: location.href,
          pageTitle: (function () {
            var node = document.querySelector('[data-testid="non-editable-product-title"]');
            var text = node && node.innerText ? node.innerText.trim() : '';
            if (!text) {
              text = (document.title || '').replace(/\u200e/g, '').replace(/\s*-\s*Apple Music.*$/, '').trim();
            }
            return text;
          })()
        };
      }

      var lastKey = '';
      function push(force) {
        var s = snapshot();
        var key = [s.title, s.artist, s.album, s.artwork, s.playing,
                   Math.round(s.position * 2), Math.round(s.duration),
                   s.src.slice(0, 48), s.pageURL].join('|');
        if (!force && key === lastKey) return;
        lastKey = key;
        post(s);
      }

      // Single gain stage: the page's own volume slider is pinned to unity so
      // Jacket's device volume is the only attenuation in the chain.
      function normaliseVolume() {
        var a = currentMedia();
        if (a && a.volume !== 1 && isFinite(a.volume)) { a.volume = 1; }
      }

      function click(selector) {
        var el = document.querySelector(selector);
        if (el) { el.click(); return true; }
        return false;
      }

      window.__jacket = function (cmd, value) {
        var a = currentMedia();
        switch (cmd) {
          case 'toggle': if (a) { a.paused ? a.play() : a.pause(); } break;
          case 'play': if (a && a.paused) a.play(); break;
          case 'pause': if (a && !a.paused) a.pause(); break;
          case 'next': click('.skip.next button'); break;
          case 'previous': click('.skip.previous button'); break;
          case 'seek': if (a && isFinite(value)) a.currentTime = value; break;
          case 'volume': if (a) a.volume = Math.max(0, Math.min(1, value)); break;
          case 'state': push(true); break;
        }
        return true;
      };

      var CSS = [
        '.chrome-player, .player-bar, .upsell-banner { display: none !important; }',
        'footer.footer--full-width { display: none !important; }',
        '::-webkit-scrollbar { width: 0px; height: 0px; }',
        'html { scrollbar-width: none; }'
      ].join('\n');

      function installStyle() {
        if (document.getElementById('jacket-chrome')) return;
        var style = document.createElement('style');
        style.id = 'jacket-chrome';
        style.textContent = CSS;
        (document.head || document.documentElement).appendChild(style);
      }

      installStyle();
      ['play', 'playing', 'pause', 'ended', 'loadedmetadata', 'durationchange', 'seeked', 'emptied']
        .forEach(function (event) {
          document.addEventListener(event, function () { normaliseVolume(); push(true); }, true);
        });

      // `didFinish` only fires after the page's `load` event, i.e. once every
      // sub-resource has arrived. Apple's CDN routinely leaves one hanging, and
      // waiting for it means the pane sits on the placeholder forever. Report
      // readiness as soon as the document actually has visible text.
      function announceReadyIfVisible() {
        if (window.__jacketReadySent) return;
        var body = document.body;
        if (!body) return;
        if (body.innerText.replace(/\s+/g, '').length < 20) return;
        window.__jacketReadySent = true;
        post({ action: 'pageReady', url: location.href });
      }
      setInterval(function () {
        installStyle();
        normaliseVolume();
        push(false);
        announceReadyIfVisible();
      }, 500);
      setTimeout(function () { push(true); }, 400);
    })();
    """#
}

/// Injects the download affordances into the page itself — next to the album's
/// play button and on every song row — because that is the whole point: the
/// blog's "copy the URL, run it in a terminal" step becomes a click.
extension AppleMusicBridge {
    static let downloadButtonScript = #"""
    (function () {
      if (window.__jacketDownloadButtons) return;
      window.__jacketDownloadButtons = true;

      var HANDLER = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.jacket;
      function post(obj) {
        try { HANDLER && HANDLER.postMessage(obj); } catch (e) {}
      }

      var ICON = '<svg viewBox="0 0 16 16" aria-hidden="true">'
        + '<path d="M8 1.6a.7.7 0 0 1 .7.7v7.1l2.1-2.1a.7.7 0 1 1 1 1L8.5 11.6a.7.7 0 0 1-1 0L4.2 8.3a.7.7 0 1 1 1-1l2.1 2.1V2.3a.7.7 0 0 1 .7-.7z"/>'
        + '<path d="M2.6 11.2a.7.7 0 0 1 .7.7v1.1h9.4v-1.1a.7.7 0 1 1 1.4 0V14a.7.7 0 0 1-.7.7H2.6a.7.7 0 0 1-.7-.7v-2.1a.7.7 0 0 1 .7-.7z"/>'
        + '</svg>';

      function pathParts() { return location.pathname.split('/').filter(Boolean); }
      function storefront() { return pathParts()[0] || 'us'; }
      function pageKind() { return pathParts()[1] || ''; }
      function pageIdentifier() {
        var parts = pathParts();
        return parts.length > 2 ? parts[parts.length - 1] : '';
      }
      function pageLabel() {
        var title = document.querySelector('[data-testid="non-editable-product-title"]');
        var text = title ? title.innerText.trim() : '';
        if (!text) {
          text = (document.title || 'Apple Music').replace(/\u200e/g, '').replace(/\s*-\s*Apple Music.*$/, '').trim();
        }
        return text || 'Apple Music';
      }

      function makeButton(cls, label, onClick) {
        var button = document.createElement('button');
        button.type = 'button';
        button.className = 'jacket-dl ' + cls;
        button.setAttribute('aria-label', label);
        button.title = label;
        button.innerHTML = ICON + (cls.indexOf('header') >= 0 ? '<span>下载</span>' : '');
        button.addEventListener('click', function (event) {
          event.preventDefault();
          event.stopPropagation();
          button.classList.add('jacket-dl--busy');
          onClick(button);
        });
        return button;
      }

      function downloadAlbum(button) {
        post({ action: 'downloadPage', label: pageLabel() });
      }

      function downloadTrack(row, button) {
        var index = parseInt(row.getAttribute('data-row') || '-1', 10);
        post({
          action: 'downloadTrack',
          albumId: pageIdentifier(),
          storefront: storefront(),
          trackIndex: index,
          trackTitle: row.getAttribute('aria-label') || '',
          label: pageLabel()
        });
      }

      function injectHeader() {
        var header = document.querySelector('[data-testid="container-detail-header"]');
        if (!header || header.querySelector('.jacket-dl--header')) return;
        var actions = header.querySelector('.primary-actions')
          || header.querySelector('[data-testid="play-button"]');
        if (!actions) return;
        var host = actions.classList && actions.classList.contains('primary-actions')
          ? actions
          : actions.parentNode;
        if (!host) return;
        var button = makeButton('jacket-dl--header', '用 apple-music-downloader 下载这一页', downloadAlbum);
        host.appendChild(button);
      }

      function injectRows() {
        if (pageKind() !== 'album') return;
        var rows = document.querySelectorAll('.songs-list-row');
        for (var i = 0; i < rows.length; i++) {
          var row = rows[i];
          if (row.querySelector('.jacket-dl--row')) continue;
          // The row's action cluster: preview / duration / "more". Older
          // markup exposes `.contextual-menu__trigger`, current markup uses
          // `.songs-list-row__context-menu`, so try both.
          var host = row.querySelector('.songs-list-row__context-menu')
            || row.querySelector('.contextual-menu__trigger')
            || row.querySelector('.songs-list-row__controls')
            || row.querySelector('.songs-list__col--time');
          if (!host || !host.parentNode) continue;
          var button = makeButton('jacket-dl--row', '下载这首曲目', function () {});
          (function (targetRow, targetButton) {
            targetButton.addEventListener('click', function (event) {
              event.preventDefault();
              event.stopPropagation();
              targetButton.classList.add('jacket-dl--busy');
              downloadTrack(targetRow, targetButton);
            });
          })(row, button);
          host.parentNode.insertBefore(button, host);
        }
      }

      function installStyle() {
        if (document.getElementById('jacket-dl-style')) return;
        var style = document.createElement('style');
        style.id = 'jacket-dl-style';
        style.textContent = [
          '.jacket-dl{display:inline-flex;align-items:center;justify-content:center;gap:6px;',
          'width:24px;height:24px;padding:0;border:0;border-radius:6px;background:transparent;',
          'color:rgba(255,255,255,.5);cursor:pointer;vertical-align:middle;transition:background .15s,color .15s}',
          '.jacket-dl:hover{background:rgba(255,255,255,.12);color:#fff}',
          '.jacket-dl svg{width:14px;height:14px;fill:currentColor;display:block}',
          '.jacket-dl--header{width:auto;height:32px;padding:0 12px;border-radius:8px;',
          'background:rgba(255,255,255,.1);color:#fff;font:600 13px -apple-system,BlinkMacSystemFont,sans-serif}',
          '.jacket-dl--busy{opacity:.55;cursor:progress}',
          '.jacket-dl--busy svg{animation:jacket-dl-pulse 1s ease-in-out infinite}',
          '@keyframes jacket-dl-pulse{0%,100%{opacity:1}50%{opacity:.25}}'
        ].join('');
        (document.head || document.documentElement).appendChild(style);
      }

      window.__jacketDownloadState = function (state) {
        var buttons = document.querySelectorAll('.jacket-dl--busy');
        for (var i = 0; i < buttons.length; i++) {
          if (state !== 'running') buttons[i].classList.remove('jacket-dl--busy');
        }
      };

      // Throttled rather than rAF-gated: a background or non-key window can
      // stop firing requestAnimationFrame, which would freeze injection.
      var lastRun = 0;
      function run() {
        var now = Date.now();
        if (now - lastRun < 400) return;
        lastRun = now;
        installStyle();
        injectHeader();
        injectRows();
      }

      run();
      new MutationObserver(run).observe(document.body || document.documentElement, {
        childList: true,
        subtree: true
      });
      setInterval(run, 1200);
    })();
    """#
}

// MARK: - Session

/// Owns the embedded Apple Music web view for the whole app lifetime, so
/// playback keeps running while the user browses the local library, and so the
/// bottom bar can drive it from anywhere.
@MainActor
final class AppleMusicSession: NSObject, ObservableObject {
    @Published private(set) var track: WebTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var artworkData: Data?
    @Published private(set) var isLoading = false
    @Published private(set) var isPageReady = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var pageAddress = "music.apple.com"
    @Published private(set) var pageTitle = ""
    @Published var storefront = "cn"

    private(set) lazy var webView: WKWebView = makeWebView()

    weak var library: LibraryStore?
    weak var downloadTool: AppleMusicDownloadTool?
    private var observations: [NSKeyValueObservation] = []
    private var artworkTask: Task<Void, Never>?
    private var artworkIdentity = ""
    private var hasLoaded = false
    private var reloadAttempts = 0
    private var lastTerminationAt = Date.distantPast
    private var terminationsInWindow = 0
    private var lastRequestedURL: URL?
    private var loadWatchdog: Task<Void, Never>?

    /// Shown in the pane when loading fails for good, with a reload affordance.
    @Published private(set) var loadFailureMessage: String?

    /// The live instance, so a diagnostic can inspect the *same* web view the
    /// window is showing (a freshly built one is never on screen and cannot be
    /// snapshotted).
    static weak var current: AppleMusicSession?

    private var messageHandler: AppleMusicMessageHandler?
    private let navigator = AppleMusicNavigator()

    var hasTrack: Bool { !(track?.isEmpty ?? true) }

    override init() {
        super.init()
        Self.current = self
        // Diagnostic only: seeds a fake now-playing so the integrated bottom bar
        // can be reviewed without signing in to Apple Music.
        if ProcessInfo.processInfo.environment["JACKET_AM_DEMO"] == "1" {
            track = WebTrack(
                title: "那天下雨了",
                artist: "周杰伦",
                album: "太阳之子",
                artworkURL: nil,
                isPreview: true
            )
            isPlaying = true
            position = 74
            duration = 188
        }
    }

    // MARK: Setup

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = true

        let controller = WKUserContentController()
        let handler = AppleMusicMessageHandler(session: self)
        messageHandler = handler
        controller.add(handler, name: "jacket")
        // `JACKET_AM_NOINJECT=1` isolates a page crash: if the web view stays
        // alive without the bridge, the injected scripts are the cause.
        let injects = ProcessInfo.processInfo.environment["JACKET_AM_NOINJECT"] != "1"
        if injects {
            controller.addUserScript(WKUserScript(
                source: AppleMusicBridge.script,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            ))
            controller.addUserScript(WKUserScript(
                source: AppleMusicBridge.downloadButtonScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            ))
        }
        configuration.userContentController = controller

        let view = WKWebView(frame: .zero, configuration: configuration)
        // Apple serves an "open the app" interstitial to anything that does not
        // look like Safari.
        view.customUserAgent = """
        Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 \
        (KHTML, like Gecko) Version/17.0 Safari/605.1.15
        """
        view.allowsMagnification = true
        view.navigationDelegate = navigator
        view.uiDelegate = navigator
        navigator.session = self

        observations = [
            view.observe(\.isLoading, options: [.initial, .new]) { [weak self] view, _ in
                let value = view.isLoading
                Task { @MainActor in self?.isLoading = value }
            },
            view.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                let value = view.canGoBack
                Task { @MainActor in self?.canGoBack = value }
            },
            view.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                let value = view.canGoForward
                Task { @MainActor in self?.canGoForward = value }
            },
            view.observe(\.url, options: [.new]) { [weak self] view, _ in
                guard let url = view.url else { return }
                Task { @MainActor in
                    self?.pageAddress = (url.host ?? "") + url.path
                    if let code = MusicCatalog.storefront(in: url) {
                        self?.storefront = code
                    }
                }
            }
        ]
        return view
    }

    func loadIfNeeded() {
        guard !hasLoaded else { return }
        hasLoaded = true
        // `JACKET_AM_URL` opens a specific page (album, song, playlist) so the
        // injected download buttons can be reviewed without navigating by hand.
        if let raw = ProcessInfo.processInfo.environment["JACKET_AM_URL"],
           let url = URL(string: raw) {
            load(url: url)
            return
        }
        load(url: URL(string: "https://music.apple.com/\(storefront)/")!)
    }

    func attach(library: LibraryStore) {
        self.library = library
    }

    // MARK: Navigation

    func load(url: URL) {
        lastRequestedURL = url
        reloadAttempts = 0
        loadFailureMessage = nil
        webView.load(URLRequest(url: url))
        armLoadWatchdog()
    }

    func loadHome() {
        load(url: URL(string: "https://music.apple.com/\(storefront)/")!)
    }

    func select(storefront code: String) {
        storefront = code
        loadHome()
    }

    func search(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var components = URLComponents(string: "https://music.apple.com/\(storefront)/search")!
        components.queryItems = [URLQueryItem(name: "term", value: trimmed)]
        if let url = components.url { load(url: url) }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() {
        loadFailureMessage = nil
        reloadAttempts = 0
        isPageReady = false
        if let target = lastRequestedURL ?? webView.url {
            load(url: target)
        } else {
            loadHome()
        }
    }
    /// Apple's web player can wedge itself on a stale service worker or a
    /// half-written cache entry; the only fix a user can apply is to drop the
    /// site data. Cookies go with it, so this is an explicit menu action.
    func resetWebDataAndReload() {
        isPageReady = false
        loadFailureMessage = nil
        let store = WKWebsiteDataStore.default()
        store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                NSLog("AM website data cleared; reloading")
                self.reload()
            }
        }
    }

    /// Called when the app becomes active again: a web process that was
    /// reclaimed while the window sat in the background leaves an empty pane,
    /// and this is the cheapest place to bring it back.
    func recoverIfNeeded() {
        guard !isPageReady else { return }
        terminationsInWindow = 0
        loadFailureMessage = nil
        reload()
    }

    func openInSafari() {
        if let url = webView.url { NSWorkspace.shared.open(url) }
    }

    // MARK: Transport

    func togglePlay() { run("toggle") }

    /// Called when local playback starts: two transports must not run at once.
    func pauseIfPlaying() {
        guard isPlaying else { return }
        run("pause")
    }
    func next() { run("next") }
    func previous() { run("previous") }
    func seek(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        position = seconds
        run("seek", value: seconds)
    }

    private func run(_ command: String, value: Double? = nil) {
        let js: String
        if let value {
            js = "window.__jacket && window.__jacket('\(command)', \(value));"
        } else {
            js = "window.__jacket && window.__jacket('\(command)');"
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: Ingest

    private static let debugBridge = ProcessInfo.processInfo.environment["JACKET_AM_DEBUG"] == "1"

    fileprivate func ingest(_ payload: [String: Any]) {
        if let action = payload["action"] as? String {
            handle(action: action, payload: payload)
            return
        }
        if let pageTitle = payload["pageTitle"] as? String, self.pageTitle != pageTitle {
            self.pageTitle = pageTitle
        }
        let title = (payload["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (payload["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (payload["album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artwork = payload["artwork"] as? String ?? ""
        let source = payload["src"] as? String ?? ""
        let playing = payload["playing"] as? Bool ?? false
        let position = payload["position"] as? Double ?? 0
        let duration = payload["duration"] as? Double ?? 0

        var previewFlag = "no"
        if title.isEmpty && artist.isEmpty {
            // Nothing loaded yet (browsing). Keep the last track visible only
            // while it is still producing sound.
            if !playing { track = nil }
        } else {
            let preview = source.contains("AudioPreview")
                || (duration > 0 && duration < 45 && source.contains("itunes-assets"))
            previewFlag = preview ? "yes" : "no"
            let next = WebTrack(
                title: title,
                artist: artist,
                album: album,
                artworkURL: highResolutionArtwork(artwork),
                isPreview: preview
            )
            if track != next { track = next }
            loadArtworkIfNeeded(next)
        }

        if self.isPlaying != playing { self.isPlaying = playing }
        if abs(self.position - position) > 0.05 { self.position = position }
        if abs(self.duration - duration) > 0.05 { self.duration = duration }
        if !isPageReady { isPageReady = true }
        if Self.debugBridge {
            let line = String(
                format: "AM state %@ · %@ · %@ · pos %.1f/%.1f · preview %@ · src %@",
                title,
                artist,
                playing ? "playing" : "paused",
                position,
                duration,
                previewFlag,
                String(source.prefix(48))
            )
            NSLog("%@", line)
        }
    }

    fileprivate func navigationFinished() {
        NSLog("AM didFinish")
        markPageReady(from: "didFinish")
        webView.evaluateJavaScript(AppleMusicBridge.script, completionHandler: nil)
        webView.evaluateJavaScript("window.__jacket && window.__jacket('state');", completionHandler: nil)
        logInjectedButtons()
    }

    /// The page is usable: it has been rendered and has visible content. This is
    /// deliberately earlier than `didFinish`, which waits for every sub-resource.
    private func markPageReady(from source: String = "page") {
        if !isPageReady { isPageReady = true }
        NSLog("AM ready from %@", source)
        loadFailureMessage = nil
        reloadAttempts = 0
        cancelLoadWatchdog()
    }

    /// The web content process can be killed under memory pressure, and a
    /// service worker can leave the view with no committed page. Both render as
    /// a permanently blank pane, so recover explicitly instead of waiting for
    /// the user to guess that reloading helps.
    fileprivate func webContentProcessDidTerminate() {
        isPageReady = false
        isPlaying = false
        track = nil
        // Reloading resets `reloadAttempts` (a successful load counts as
        // success), so a process that dies right after every load would loop
        // forever. Rate-limit on wall time instead.
        let now = Date()
        if now.timeIntervalSince(lastTerminationAt) > 20 {
            terminationsInWindow = 0
        }
        lastTerminationAt = now
        terminationsInWindow += 1
        // The web process is reclaimed by WebKit/system services (in practice:
        // a stale GPU/CDM service on a long-running session). Reloading is the
        // only recovery, so keep trying with a backoff instead of giving up and
        // leaving the pane blank. Reloading resets `reloadAttempts`, hence the
        // wall-clock window above.
        guard terminationsInWindow <= 6 else {
            loadFailureMessage = "系统网页服务没有响应。重启电脑可以彻底恢复；也可以点「重新载入」再试。"
            return
        }
        reloadAttempts += 1
        // 0.4s, 0.8s, 1.6s, 3.2s … so a wedged system does not flash.
        let delay = min(0.4 * pow(2, Double(terminationsInWindow - 1)), 4)
        NSLog("AM web content terminated; reloading in %.1fs (%d in window)", delay, terminationsInWindow)
        let target = lastRequestedURL ?? URL(string: "https://music.apple.com/\(storefront)/")!
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.webView.load(URLRequest(url: target))
        }
    }

    /// A navigation error is only worth surfacing when it leaves the pane
    /// empty; redirects and sub-resource failures must stay silent.
    fileprivate func noteLoadFailure(_ reason: String) {
        NSLog("AM navigation failed: %@", reason)
        guard !isPageReady else { return }
        loadFailureMessage = reason
    }

    /// A load that never renders leaves the pane on the placeholder forever.
    /// Watch for it, retry once, then report *why* (a network probe separates a
    /// broken connection from a page that simply never painted).
    private func armLoadWatchdog() {
        cancelLoadWatchdog()
        loadWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 16_000_000_000)
            guard let self, !Task.isCancelled, !self.isPageReady else { return }
            let target = self.lastRequestedURL
                ?? URL(string: "https://music.apple.com/\(self.storefront)/")!
            guard self.reloadAttempts < 2 else {
                let probe = await Self.probeNetwork(target)
                self.loadFailureMessage = probe
                    ?? "页面 16 秒内没有渲染出内容。可以点「重新载入」，或在 Safari 中打开确认站点是否可用。"
                return
            }
            self.reloadAttempts += 1
            NSLog("AM load watchdog fired; retrying (%d)", self.reloadAttempts)
            self.webView.load(URLRequest(url: target))
            self.armLoadWatchdog()
        }
    }

    private func cancelLoadWatchdog() {
        loadWatchdog?.cancel()
        loadWatchdog = nil
    }

    /// A plain URLSession request to the same host: if this fails, the blank
    /// pane is a network/DNS/proxy problem rather than a rendering one.
    private static func probeNetwork(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.httpMethod = "GET"
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                return "服务器返回 HTTP \(http.statusCode)，页面没有渲染。"
            }
            return nil
        } catch {
            return "无法访问 \(url.host ?? "服务器")：\(error.localizedDescription)"
        }
    }

    /// Diagnostic aid (`JACKET_AM_DEBUG=1`): how many download affordances the
    /// page actually accepted.
    private func logInjectedButtons() {
        guard Self.debugBridge else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard let self else { return }
            let js = """
            (() => JSON.stringify({
              header: document.querySelectorAll('.jacket-dl--header').length,
              rows: document.querySelectorAll('.jacket-dl--row').length,
              rowsTotal: document.querySelectorAll('.songs-list-row').length
            }))();
            """
            let result = (try? await self.webView.evaluateJavaScript(js)) as? String ?? "?"
            NSLog("AM buttons %@", result)
        }
    }

    private func highResolutionArtwork(_ raw: String) -> URL? {
        guard !raw.isEmpty else { return nil }
        let upgraded = raw.replacingOccurrences(
            of: "/\\d+x\\d+bb\\.",
            with: "/600x600bb.",
            options: .regularExpression
        )
        return URL(string: upgraded) ?? URL(string: raw)
    }

    private func loadArtworkIfNeeded(_ track: WebTrack) {
        guard let url = track.artworkURL else {
            if artworkData != nil { artworkData = nil }
            artworkIdentity = ""
            return
        }
        guard artworkIdentity != track.identity else { return }
        artworkIdentity = track.identity
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            let data = try? await URLSession.shared.data(from: url).0
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.artworkIdentity == track.identity else { return }
                self.artworkData = data
            }
        }
    }


    // MARK: Download

    /// The blog's rule: hand the tool a trimmed `…/album/<id>` link, never the
    /// long share URL with the Japanese slug in the middle.
    var canonicalPageURL: URL? {
        guard let url = webView.url else { return nil }
        return AppleMusicDownloadTool.canonicalURL(from: url)
    }

    /// Only album / song / playlist pages have something the downloader can
    /// take; the browse pages (new, radio, search) do not.
    var canDownloadCurrentPage: Bool {
        let parts = pageAddress.split(separator: "/")
        guard parts.count >= 3 else { return false }
        return ["album", "song", "playlist"].contains(String(parts[2]))
    }

    /// Clears the spinner the injected page buttons set when they are clicked.
    func setWebDownloadBusy(_ busy: Bool) {
        let state = busy ? "running" : "idle"
        webView.evaluateJavaScript(
            "window.__jacketDownloadState && window.__jacketDownloadState('\(state)');",
            completionHandler: nil
        )
    }

    func downloadCurrentPage() {
        guard let url = canonicalPageURL else { return }
        let label = pageTitle.isEmpty ? url.lastPathComponent : pageTitle
        downloadTool?.enqueue(url: url, label: label)
    }

    fileprivate func handle(action: String, payload: [String: Any]) {
        switch action {
        case "pageReady":
            markPageReady(from: "DOMContent")
        case "downloadPage":
            guard let url = canonicalPageURL else { return }
            let label = payload["label"] as? String ?? (pageTitle.isEmpty ? "Apple Music" : pageTitle)
            downloadTool?.enqueue(url: url, label: label)
        case "downloadTrack":
            Task { await enqueueTrack(payload) }
        default:
            break
        }
    }

    /// A row only carries its title and position; the tool needs a song id, so
    /// the album is resolved through the catalogue lookup — which also walks
    /// storefronts, since a CN album page can be served from the US catalogue.
    private func enqueueTrack(_ payload: [String: Any]) async {
        guard let albumID = payload["albumId"] as? String,
              let storefront = payload["storefront"] as? String,
              let index = payload["trackIndex"] as? Int else { return }
        let title = payload["trackTitle"] as? String ?? ""
        let label = payload["label"] as? String ?? title

        guard let resolved = await resolveTrack(
            albumID: albumID,
            storefront: storefront,
            index: index,
            title: title
        ) else {
            downloadTool?.reportFailure(
                label: title.isEmpty ? label : title,
                reason: "解析不到这首曲目的 id，请在网页里改用专辑按钮整张下载。"
            )
            return
        }
        // `/song/<id>` is the tool's dedicated single-track path (`ripSong`);
        // `?i=` on an album URL is only used as a starting point there.
        guard let url = URL(string: "https://music.apple.com/\(resolved.storefront)/song/\(resolved.trackID)") else { return }
        downloadTool?.enqueue(url: url, label: title.isEmpty ? label : title)
    }

    private func resolveTrack(
        albumID: String,
        storefront: String,
        index: Int,
        title: String
    ) async -> (storefront: String, trackID: Int)? {
        guard let pageURL = URL(string: "https://music.apple.com/\(storefront)/album/\(albumID)"),
              let tracks = try? await MusicCatalog.lookup(appleMusicURL: pageURL),
              !tracks.isEmpty else {
            return nil
        }
        let resolvedStorefront = tracks
            .first { $0.storeURL != nil }
            .flatMap { $0.storeURL.flatMap(MusicCatalog.storefront(in:)) }
            ?? storefront
        let match = tracks.first { $0.title.caseInsensitiveCompare(title) == .orderedSame }
            ?? (tracks.indices.contains(index) ? tracks[index] : tracks.first)
        guard let match else { return nil }
        return (resolvedStorefront, match.id)
    }
}

// MARK: - Delegate plumbing

/// Kept off the main actor so WebKit can call it from its own queue without
/// tripping actor isolation; every hop back lands on the main actor.
final class AppleMusicMessageHandler: NSObject, WKScriptMessageHandler {
    weak var session: AppleMusicSession?

    init(session: AppleMusicSession) {
        self.session = session
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let payload = message.body as? [String: Any] else { return }
        Task { @MainActor [weak self] in
            self?.session?.ingest(payload)
        }
    }
}

final class AppleMusicNavigator: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var session: AppleMusicSession?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            self?.session?.navigationFinished()
        }
    }

    /// The web content process died (memory pressure, a killed child process,
    /// or a stuck service worker). Without this the pane stays blank forever.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor [weak self] in
            self?.session?.webContentProcessDidTerminate()
        }
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsError = error as NSError
        // -999 is "cancelled", which happens on every redirect and is normal.
        guard nsError.code != NSURLErrorCancelled else { return }
        Task { @MainActor [weak self] in
            self?.session?.noteLoadFailure(nsError.localizedDescription)
        }
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        Task { @MainActor [weak self] in
            self?.session?.noteLoadFailure(nsError.localizedDescription)
        }
    }

    /// Links opened with `target="_blank"` would otherwise be dropped.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

// MARK: - Hosting

struct AppleMusicWebHost: NSViewRepresentable {
    @ObservedObject var session: AppleMusicSession

    func makeNSView(context: Context) -> WKWebView {
        session.webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
