import WebKit

/// Installed only in a local main document with known VP9 alpha sources.
/// There is no polling, frame callback or replacement player.
enum WebAlphaMovieScript {
    // A silent 96×64, three-frame libvpx-vp9 clip generated from solid colour
    // with three vertical alpha bands (0, 128, 255). Also used in decoder tests.
    static let probe = """
        GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwEAAAAAAAKsEU2bdLpNu4tTq4QVSalmU6yBoU27i1Or
        hBZUrmtTrIHWTbuMU6uEElTDZ1OsggE2TbuMU6uEHFO7a1OsggKW7AEAAAAAAABZAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
        AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmsCrX
        sYMPQkBNgIxMYXZmNjMuMS4xMDJXQYxMYXZmNjMuMS4xMDJEiYhAf0AAAAAAABZUrmvbrgEAAAAAAABS14EBc8WIk9d1v8Yf
        uOucgQAitZyDdW5kiIEAhoVWX1ZQOYOBASPjg4QJ7yGq4JSwgWC6gUCagQJTwIEBVbCEVbmBAVXugQHsAQAAAAAAAAIAABJU
        w2f+c3OfY8CAZ8iZRaOHRU5DT0RFUkSHjExhdmY2My4xLjEwMnNz2WPAi2PFiJPXdb/GH7jrZ8ikRaOHRU5DT0RFUkSHl0xh
        dmM2My4xLjEwMiBsaWJ2cHgtdnA5Z8ihRaOIRFVSQVRJT05Eh5MwMDowMDowMC41MDAwMDAwMDAAH0O2dUDX54EAoOqhroEA
        AACCSYNCAAXwA/YAOCQcGAAAACAAAHi5+7gAx///+iQ4f///89oBmaxDgAB1obemte6BAaWwgkmDQgAF8AP2ADgkHBgAAABg
        fY69oAAAeLZw+gKxirHvVhTB2BpNNE+xLA2WjNAAoLKhk4EApwCGAECSnABAAAACAABY9gB1oZamlO6BAaWPhgBAkpwAQAAA
        AgAAWPYA+4L/WaCyoZOBAU0AhgBAkpwAQAAAAgAAWPYAdaGWppTugQGlj4YAQJKcAEAAAAIAAFj2APuC/1ocU7trkbuPs4EA
        t4r3gQHxggG58IED
        """

    @MainActor
    static func make(pairs: [[String]]) -> WKUserScript? {
        guard let data = try? JSONEncoder().encode(pairs) else { return nil }
        let source = """
        (() => {
          if (location.protocol !== "file:") return;
          const routes = new Map(\(String(decoding: data, as: UTF8.self)));
          \(decoderCheck)
          \(deferredSource)
          \(mediaControls)
          \(markupAndErrors)
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    // Probe the installed decoder on first use. All sections run in one closure.
    private static let decoderCheck = """
        const media = HTMLMediaElement.prototype;
        const video = HTMLVideoElement.prototype;
        const play = media.play, pause = media.pause, load = media.load;
        const remove = video.removeAttribute, set = video.setAttribute;
        const fetchMovie = window.fetch.bind(window);
        const pending = new WeakMap();
        const original = new WeakMap();
        const denied = new Set();
        const src = Object.getOwnPropertyDescriptor(media, "src");
        if (!src?.set) return;
        let support;
        // canPlayType succeeds on decoders that silently discard the mask.
        // Inspect a synthetic clip once, never the wallpaper's own pixels.
        function testDecoder() {
          return new Promise(resolve => {
            const probe = document.createElement("video");
            const timeout = setTimeout(() => finish(false), 1000);
            function finish(native) {
              clearTimeout(timeout);
              probe.onloadeddata = probe.onerror = null;
              probe.removeAttribute("src");
              resolve(native);
            }
            probe.muted = true;
            probe.preload = "auto";
            probe.onerror = () => finish(false);
            probe.onloadeddata = () => {
              try {
                const c = document.createElement("canvas");
                c.width = 96; c.height = 64;
                const ctx = c.getContext("2d");
                ctx.drawImage(probe, 0, 0);
                const [a,b,d] = [16,48,80].map(x => ctx.getImageData(x,32,1,1).data[3]);
                finish(a < 8 && Math.abs(b - 128) < 8 && d > 247);
              } catch { finish(false); }
            };
            src.set.call(probe, "data:video/webm;base64,\(probe.filter { !$0.isWhitespace })");
            load.call(probe);
          });
        }
        """

    private static let deferredSource = """
        function forget(v) {
          const request = pending.get(v);
          if (request) {
            pending.delete(v);
            request.controller.abort();
          }
          const old = original.get(v);
          if (old?.child && old.child.src === old.target) set.call(old.child, "src", old.attribute);
          original.delete(v);
        }

        // Preserve native source selection. An injected video.src would hide
        // all source elements on the next load, even after an author edit.
        function prepareMarkup(v) {
          if (pending.has(v) || original.has(v)) return false;
          if (v.hasAttribute("src")) return prepare(v, src.get.call(v));
          for (const child of v.children) {
            if (!(child instanceof HTMLSourceElement) || !child.src) continue;
            if (child.media && !matchMedia(child.media).matches) continue;
            if (child.type && !v.canPlayType(child.type)) continue;
            return prepare(v, child.src, child);
          }
          return false;
        }

        // WebKit cancels a media range request after roughly ten seconds.
        // Prepare with a HEAD request first, then let WebKit handle the video.
        function prepare(v, value, child = null) {
          if (value instanceof URL) value = value.href;
          if (typeof value !== "string" || v.srcObject) return false;
          let url;
          try { url = new URL(value, document.baseURI); } catch { return false; }
          if (url.protocol !== "file:") return false;
          const href = url.href, fragment = url.hash;
          url.search = ""; url.hash = "";
          const route = routes.get(url.href);
          if (!route || denied.has(route)) return false;
          forget(v);
          const request = {href, route, child, target:route + fragment, attribute:child?.getAttribute("src"),
                           controller:new AbortController(), revision:0};
          pending.set(v, request);
          if (v.hasAttribute("src") || v.currentSrc) {
            pause.call(v);
            if (!child) {
              remove.call(v, "src");
              if (!v.querySelector("source")) load.call(v);
            }
          }
          support ??= testDecoder();
          request.ready = support.then(async native => {
              if (native) { routes.clear(); return false; }
              if (request.controller.signal.aborted) return false;
              try {
                const response = await fetchMovie(route, {method:"HEAD", signal:request.controller.signal});
                return response.ok;
              } catch { return false; }
            }).then(ok => {
              if (pending.get(v) !== request) return false;
              pending.delete(v);
              if (v.srcObject) return false;
              if (child && (child.parentElement !== v || child.src !== href || v.hasAttribute("src"))) return false;
              const seek = v.currentTime, rate = v.playbackRate;
              if (ok) original.set(v, request);
              else denied.add(route);
              if (child) {
                if (ok) set.call(child, "src", request.target);
                load.call(v);
              } else {
                src.set.call(v, ok ? request.target : href);
              }
              if (v.playbackRate !== rate) v.playbackRate = rate;
              if (seek > 0) v.currentTime = seek;
              return true;
            });
          return true;
        }
        """

    private static let mediaControls = """
        // Script-created overlays may play before they enter the DOM.
        Object.defineProperty(video, "src", {
          configurable:true, enumerable:src.enumerable,
          get() {
            const request = pending.get(this) || original.get(this);
            return request && !request.child ? request.href : src.get.call(this);
          },
          set(value) {
            if (!prepare(this, value)) { forget(this); src.set.call(this, value); }
          }
        });
        video.setAttribute = function(name, value) {
          if (typeof name === "string" && name.toLowerCase() === "src") {
            if (prepare(this, value)) return;
            forget(this);
          }
          return set.apply(this, arguments);
        };
        video.removeAttribute = function(name) {
          if (typeof name === "string" && name.toLowerCase() === "src") forget(this);
          return remove.apply(this, arguments);
        };
        video.load = function() {
          const request = pending.get(this) || original.get(this);
          if (request?.child) forget(this);
          if (!pending.has(this) && !prepareMarkup(this)) return load.call(this);
        };
        video.play = function() {
          // A page can call play before the first loadstart event.
          prepareMarkup(this);
          const request = pending.get(this);
          if (!request) return play.call(this);
          const revision = request.revision;
          return request.playing ??= request.ready.then(active => {
            if (!active || revision !== request.revision) throw new DOMException("Playback interrupted", "AbortError");
            return play.call(this);
          });
        };
        video.pause = function() {
          const request = pending.get(this);
          if (request) { request.revision++; request.playing = null; }
          return pause.call(this);
        };
        """

    private static let markupAndErrors = """
        // Parser-created sources do not pass through the JavaScript setters.
        document.addEventListener("loadstart", event => {
          const v = event.target;
          if (!(v instanceof HTMLVideoElement) || pending.has(v) || original.has(v)) return;
          const resume = !v.paused;
          if (prepareMarkup(v) && resume) v.play().catch(() => {});
        }, true);
        document.addEventListener("error", event => {
          const node = event.target;
          const v = node instanceof HTMLSourceElement ? node.parentElement : node;
          const request = original.get(v);
          if (!request) return;
          const failed = request.child ? request.child.src : src.get.call(v);
          if (failed !== request.target) return;
          event.stopImmediatePropagation();
          const resume = !v.paused, rate = v.playbackRate, seek = v.currentTime;
          denied.add(request.route);
          forget(v);
          if (request.child) load.call(v);
          else src.set.call(v, request.href);
          if (v.playbackRate !== rate) v.playbackRate = rate;
          if (seek > 0) v.currentTime = seek;
          if (resume) play.call(v).catch(() => {});
        }, true);
        """
}
