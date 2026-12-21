# AGENTS.md

## Language (highest priority — applies to every task)
- **All responses to the user MUST be written in Chinese (简体中文).** This applies to explanations, summaries, plans, questions, and progress updates — regardless of the language the user writes in.
- **All git commit messages MUST be written in Chinese (简体中文).** Subject line in Chinese, body (if any) in Chinese. Conventional-commit prefixes (`feat:`, `fix:`, `refactor:`, ...) may stay in English; the description after the prefix is Chinese.
- PR titles/descriptions and issue comments created via `gh` also use Chinese.
- Keep code identifiers, file paths, CLI commands, log strings, and API field names in their original language — do NOT translate code.
- Code comments: match the surrounding file's existing convention; do not mass-translate existing comments.

## Start Here (read this first, then TRUST it)
- **This file is the authoritative architecture snapshot. On a fresh session, DO NOT spin up an explore/search agent to "rediscover" how the codebase is laid out — the map below (Architecture + Adding A New Data Source + the file index) is already the answer.** Only read specific source files when you are about to edit them or need an exact selector/signature. Reserve exploration for genuinely new/undocumented areas.
- `README.md` is the user-facing Chinese overview; for code truth (deps, bootstrap, active sources), treat `pubspec.yaml`, `lib/main.dart`, and `lib/app/di/injection.dart` as authoritative.
- The list of "which data sources exist / which services are wired" is intentionally NOT duplicated here (it rots). It lives in exactly two always-current places: `lib/data/sources/*.dart` (one file per source) and the `registry.register(...)` block in `lib/app/di/injection.dart`. `rtk ls lib/data/sources` + a quick read of the register block tells you the full active set in seconds — no explore agent needed.
- A `graphify` knowledge graph exists at `graphify-out/`. `graph.html` is for a **human** to browse interactively; `GRAPH_REPORT.md` is a community index that is not useful for agent cold-start (prefer the architecture map in this file instead). After changing code, run `graphify update .` to refresh it (AST-only, no API cost).

## Commands
- **First build after a fresh clone / `git clean`: run `bash tools/prefetch_wasm_run.sh` before any `flutter build`/`flutter run`.** Without it the build dies with `FileSystemException: Could not find binary.` (see "wasm_run Native Libs" below).
- Install/update Dart deps: `flutter pub get`
- Full static check: `flutter analyze`
- Focused static check: `flutter analyze lib/path/to/file.dart`
- Safe focused unit test: `flutter test test/data/sources/copy_manga_test.dart`
- Web dev helper: `./tools/run_web.sh` starts the local CORS proxy and then runs `flutter run -d chrome`.
- Proxy-only web debugging: `node tools/cors_proxy.js` from the repo root, or `node cors_proxy.js` inside `tools/`.
- CORS proxy tests: `node --test tools/cors_proxy.test.js`. Proxy deps live in `tools/package.json` (`npm install` inside `tools/`), separate from the Flutter project.

## Test And Verification Quirks
- Manual live-network verification scripts live under `tools/manual_checks/` (e.g. `tools/manual_checks/verify_jmc_api.dart`, `tools/manual_checks/verify_pica_images.dart`, `tools/manual_checks/verify_ehentai_chapter.dart`, and `tools/manual_checks/check_jmc_chapters.dart`) and are meant to be run explicitly with `dart run tools/manual_checks/...`. All files under `test/` are offline unit/widget tests runnable via `flutter test`.
- `tools/manual_checks/check_all_sources.dart` is an on-demand full-source discovery health check driven via `flutter test` (outside `test/`, so default `flutter test` never triggers it in CI). It replaces Flutter test's mock `HttpOverrides` with `MyHttpOverrides` + `SourceNetworkRouter` in `setUpAll` and probes `repository.getDiscovery` with bounded concurrency:
  ```sh
  flutter test --no-pub --reporter expanded tools/manual_checks/check_all_sources.dart \
    --dart-define=PROXY=127.0.0.1:7890 \
    --dart-define=SOURCES=mhgm,manwaye
  ```
  Optional `--dart-define` flags: `PROXY` (empty = direct), `SOURCES` (comma-separated IDs; empty = all enabled sources), `INCLUDE_DISABLED=true`, `CONCURRENCY=6`, `TIMEOUT_SEC=12`, `STRICT=true`.
- `tools/manual_checks/verify_pica_images.dart` expects an upstream proxy, and its file header documents the intended form: `HTTPS_PROXY="http://127.0.0.1:2222" dart run tools/manual_checks/verify_pica_images.dart`.

## Architecture
- App startup is in `lib/main.dart`: it installs permissive `HttpOverrides`, calls `configureDependencies()`, initializes `DownloadManager` and `AuthStore`, restores per-source auth into every registered source, applies persisted disabled sources and proxy settings, then calls `runApp(const ComicReaderApp())`.
- Dependency injection is manual in `lib/app/di/injection.dart`. `injectable`, `build_runner`, and `injectable_generator` are present in `pubspec.yaml`, but there are no generated DI files in the repo; when adding services or sources, register them manually there.
- The source-plugin boundary is `lib/data/sources/manga_source.dart`. Concrete sources live in `lib/data/sources/*.dart`, and the active set is assembled in `SourceRegistry` during `configureDependencies()`.
- `lib/data/repositories/manga_repository_impl.dart` (+ `fetch_pipeline.dart`) is the core fetch pipeline: it merges stored auth headers into requests, routes all network access through `HttpClient`, handles generic multi-domain fallback (`customBaseUrl` / `fallbackBaseUrls`) plus Wu55 dynamic domain discovery, expands paginated chapter fetches, and resolves E-Hentai image-page indirection.
- `HttpClient.execute()` (`lib/data/remote/http_client.dart`) is the single exit for every request. On native it can route a request through the WebView-fetch channel instead of Dio when `extra['useWebViewFetch'] == true` and `extra['cloudflareUrl']` is set (see Cloudflare section).
- Routing lives in `lib/app/router/app_router.dart` and `lib/app/router/routes.dart`. The shell tabs are home, discovery, and settings; search/detail/reader/webview are full-screen routes outside the shell. `routes.dart` helpers (`detailPath`/`readerPath`/`webviewPath`) `Uri.encodeComponent` each path param, so a `mangaId`/`chapterId` may contain a slash only if the source's own id already avoids literal slashes — do not build these routes by hand.

### Key File Index (what-is-where — use this instead of searching)
| Concern | File(s) |
| --- | --- |
| App bootstrap / startup order | `lib/main.dart` |
| Manual DI + source registration | `lib/app/di/injection.dart` |
| Source plugin base class (the contract) | `lib/data/sources/manga_source.dart` |
| Concrete sources (one per site) | `lib/data/sources/*.dart` |
| Source registry (active set) | `lib/data/sources/source_registry.dart` |
| Core fetch pipeline (prepare→HTTP→parse) | `lib/data/repositories/manga_repository_impl.dart` |
| Single network exit (Dio + WebView-fetch) | `lib/data/remote/http_client.dart` |
| Per-source proxy router & config | `lib/data/remote/source_network_router.dart`, `lib/core/models/source_network_config.dart` |
| Cloudflare WebView fetcher (native) | `lib/data/remote/webview_fetcher_native.dart` (+ `_stub`/conditional `webview_fetcher.dart`) |
| Request config model | `lib/core/models/fetch_config.dart` |
| Domain entities | `lib/domain/entities/` (`manga.dart`, `chapter.dart`, `plugin_info.dart`; re-exported via `entities.dart`) |
| Routing | `lib/app/router/app_router.dart`, `lib/app/router/routes.dart` |
| Local persistence | `lib/data/local/local_storage_io.dart` (native), `local_storage_web.dart` (web) |
| Reader dual-page & border crop | `lib/presentation/reader/spread_layout_calculator.dart`, `lib/presentation/reader/border_crop_detector.dart` |
| Web CORS proxy + TLS impersonation | `tools/cors_proxy.js`, `tools/run_web.sh` |
| State management | `flutter_bloc` Cubits under `lib/presentation/**/bloc/` |

Mental model in one line: **a source is a pure function** — `prepare*Fetch()` turns (page/keyword/id) into a `FetchConfig`, `parse*()` turns the raw response (HTML `String` by default) into domain entities. Everything else (network, cookie/auth merge, Cloudflare, pagination expansion) is the framework's job in `manga_repository_impl.dart` + `http_client.dart`; sources never touch the network.

## Adding A New Data Source

This is the most common task in this repo. Steps:

1. Create `lib/data/sources/your_source.dart` extending `MangaSource`.
2. Import and register it in `lib/app/di/injection.dart` via `registry.register(YourSource())`.
3. Run `flutter analyze lib/data/sources/your_source.dart` to verify.

**Design pattern — Prepare/Parse separation:**
- `prepare*Fetch()` builds a `FetchConfig` (URL, headers, params). It does NO network I/O.
- `parse*()` receives the raw response and returns domain entities.
- The framework calls HTTP between them — sources never touch `HttpClient` directly.

**Key method pairs to implement:**
- `prepareDiscoveryFetch` / `parseDiscovery` → `List<MangaSummary>`
- `prepareSearchFetch` / `parseSearch` → `List<MangaSummary>`
- `prepareMangaInfoFetch` / `parseMangaInfo` → `MangaDetail` (with `chapters` list)
- `prepareChapterListFetch` / `parseChapterList` → return `null` from prepare if chapters are embedded in the info page
- `prepareChapterFetch` / `parseChapter` → `ChapterResult` (images + pagination)

**Common pitfalls when scraping HTML sources:**
- Many Chinese manga sites use `onclick="send_app_msg(...)"` or similar JS callbacks instead of `<a href>` links. Always inspect the actual HTML with curl before assuming standard anchor tags.
- Image elements often use `data-src` (lazy loading) with `src` set to a placeholder GIF. Always check `data-src` first.
- Cover images may use a different CDN subdomain than chapter images.
- Chapter IDs should be stable identifiers derivable from the URL structure (e.g., `section_chapter` format).
- If a source returns paginated chapters, implement `canLoadMore`/`nextPage` in `ChapterResult`.

**Data model quick reference:**
- `MangaSummary`: id, sourceId, title, coverUrl, author, latestChapter?, updateTime?, headers?
- `MangaDetail`: adds description?, tags, status (ongoing/completed/unknown), chapters
- `ChapterItem`: id, mangaId, title, href?
- `ChapterImage`: url, scrambleType (default none), headers?
- `ChapterResult`: chapter (with images), canLoadMore, nextPage?, nextExtra?
- `FetchConfig`: url, method?, headers?, queryParameters?, body?, timeout?, extra?, responseType?
- `FilterOption` / `FilterChoice`: for discovery/search filter dropdowns

## Platform And Storage Quirks
- Native builds trust all SSL certs in `MyHttpOverrides`; when proxying on Android emulators, `127.0.0.1`/`localhost` is rewritten to `10.0.2.2`.
- Per-source proxy routing and domain fallback:
  - `SourceNetworkRouter` (`lib/data/remote/source_network_router.dart`) compiles global proxy settings, built-in `defaultBypassHosts`, each source's `associatedHosts` (`customBaseUrl` + `defaultBaseUrl` + `href` + `cloudflareUrl` + `candidateBaseUrls` + `extraProxyHosts`), and persisted `SourceNetworkConfig` (`followGlobal` / `direct` / `useGlobalProxy` / `customProxy`) into deterministic suffix-matched proxy rules. Native applies them in `MyHttpOverrides.findProxy`; Web syncs `hostRules` to `POST /__proxy_config` and attaches per-request `X-Proxy-Target-Policy` in `CorsProxyInterceptor`.
  - Any `MangaSource` can declare `fallbackBaseUrls` (and `extraProxyHosts` for image CDNs) alongside user-configurable `customBaseUrl` (sources with multi-endpoint architectures set `supportsCustomBaseUrl => false`). When `customBaseUrl` is set, `effectiveBaseUrl` pins to `customBaseUrl` (`maxDomainRetries == 0`); otherwise `MangaSource.candidateBaseUrls` orders `[defaultBaseUrl, ...fallbackBaseUrls]` and `FetchPipeline.executeWithFallback()` automatically rotates domains on network timeouts, connection errors, non-CF 403, and 502/503/504/520-526 responses (skipping rotation on Cloudflare challenge pages).
- Web requests are expected to flow through the local CORS proxy at `http://localhost:9090/`. `CorsProxyInterceptor`, `ImageProxy`, the web settings UI, and the Pica token registration flow all depend on that server being up.
- `tools/cors_proxy.js` also supports dynamic upstream proxy and per-host policy changes through `GET/POST /__proxy_config` (plus per-request `X-Proxy-Target-Policy`), and `tools/run_web.sh` starts it with `HTTPS_PROXY="http://127.0.0.1:2222"` by default.
- Cloudflare handling is platform-specific: native uses `flutter_inappwebview` to capture cookies automatically, while web falls back to the manual cookie-paste flow in `lib/presentation/webview/webview_web.dart`.
- Persistent app state is JSON in the app documents directory on native (`lib/data/local/local_storage_io.dart`) and `window.localStorage` keys prefixed with `comic_reader_` on web (`lib/data/local/local_storage_web.dart`).
- Chapter downloads and local image cache are native-only. `ChapterCacheService` is effectively a no-op on web.

## wasm_run Native Libs (`native_libs/`)
`wasm_run` / `wasm_run_flutter` (used to descramble 花火's `reader.wasm`) ship a native-assets build hook that, in its default `buildMode: fetch`, downloads a prebuilt dylib from GitHub Releases *during* `flutter build`. That hook uses a bare `HttpClient()` — it ignores `HTTPS_PROXY` and has zero retries, so a single TLS hiccup fails the whole build with `HandshakeException: Connection terminated during handshake`.
- `pubspec.yaml` therefore pins `hooks: user_defines: wasm_run: {buildMode: local, localPath: native_libs/, assetName: $libraryName-dynamic-$target}`. The trailing slash is mandatory (`LocalBuildMode` does `localPath.resolve(assetName)`).
- **`assetName` must be pinned to `dynamic` or every `--release` build breaks.** The hook's default asset template is `$libraryName-$libraryType-$target`, and `$libraryType` flips to `static` whenever `input.config.linkingEnabled` is true — which Flutter sets for *release* builds. Upstream's GitHub Release publishes **only** dynamic artifacts (18 assets, zero `-static-`), so a release build in the default `fetch` mode dies with `Exception: Sha256 hash for the asset wasm_run_dart-static-<target> was not provided`, and in `local` mode with `Could not find binary` for the same non-existent name. Pinning the template is safe because `buildStatic` only picks *which asset name to look up*: `CodeAsset.linkMode` is hardcoded `DynamicLoadingBundled()` and `LocalBuildMode` always emits the dylib file name, so debug and release share one dynamic library. Verified: `flutter build apk --release --split-per-abi` and `flutter build macos --release` both succeed and bundle the right per-arch library.
- `tools/prefetch_wasm_run.sh` fetches those binaries via curl (honours `HTTPS_PROXY`, 6 retries, sha256-verified, idempotent). Platform groups: `macos | ios | android | windows | linux`; no args = whatever the current host can build; `--all` = everything.
- `native_libs/` is gitignored (~46 MB) and survives `flutter clean`. File names must stay exactly `wasm_run_dart-dynamic-<rust-target>` (no extension) — that is the lookup key.
- In `local` mode there is **no network fallback**: a missing file raises `FileSystemException: Could not find binary.`
- CI: `.github/workflows/ci.yml` prefetches the Linux binary and exports `WASM_RUN_DART_DYNAMIC_LIBRARY` before `flutter test`; `.github/workflows/release.yml` runs the script right before each `flutter build` (macOS/Windows/Android jobs).
- Upgrading `wasm_run` requires updating both `WASM_RUN_RELEASE` and the sha256 table in the script; copy them from `~/.pub-cache/hosted/pub.dev/wasm_run-<ver>/hook/build.dart` (`assetsSha256`).
- **`flutter test` does not auto-wire native code assets**, so `wasm_run` falls back to `WASM_RUN_DART_DYNAMIC_LIBRARY` (checked first) or `DynamicLibrary.open('wasm_run_dart.framework/wasm_run_dart')`. Pass the env var to run 花火 wasm tests (`hanabi_wasm_unscrambler_test.dart`, `hanabi_chapter_decryptor_test.dart`, `chapter_image_pipeline_hanabi_test.dart`) without staging temp directories:
  ```sh
  WASM_RUN_DART_DYNAMIC_LIBRARY="$PWD/native_libs/wasm_run_dart-dynamic-aarch64-apple-darwin" \
    flutter test test/data/repositories/hanabi_wasm_unscrambler_test.dart
  ```

## ONNX Runtime Local Pods (`native_libs/onnxruntime_pods/`)
`flutter_onnxruntime` (1.6.3) depends on CocoaPods `onnxruntime-c` / `onnxruntime-objc` `1.23.0`, whose upstream Trunk podspecs point to `https://download.onnxruntime.ai/` — a retired Azure Edge CDN host that now fails with TLS cert mismatch + HTTP 404 (`microsoft/onnxruntime#34408`), breaking fresh macOS/iOS builds in CI and after `Pods` clean.
- `tools/prefetch_onnxruntime_pods.sh` stages self-contained local pods under `native_libs/onnxruntime_pods/` from SHA256-verified GitHub Release archives (`masicai/onnxruntime-swift-package-manager` `1.23.1` + `microsoft/onnxruntime` `v1.23.0`) and normalises XCFramework slice binary names to `libonnxruntime.a` so `onnxruntime-objc`'s `-lonnxruntime` linker flag resolves cleanly.
- `macos/Podfile` and `ios/Podfile` auto-invoke `tools/prefetch_onnxruntime_pods.sh` if the local podspecs are missing and override `onnxruntime-c` / `onnxruntime-objc` via `:path => '../native_libs/onnxruntime_pods/...'`. `.github/workflows/release.yml` also runs the script explicitly before `flutter build macos`.

## Cloudflare / TLS Fingerprint Sources (manga18.club)
Some sources sit behind Cloudflare's TLS/JA3 fingerprint check, which rejects Dart/Dio (BoringSSL) and Node/OpenSSL requests with 403 even with valid cookies and a browser UA. `cf_clearance` is bound to TLS fingerprint + UA + exit IP together, so a cookie captured in a real browser is useless from a mismatched TLS stack. Both platforms solve this without changing source code:
- **Native**: a source sets `usesWebViewFetch => true` (see `manga_source.dart` getter, default false) and `cloudflareUrl`. `FetchPipeline.mergeHeaders()` (`lib/data/repositories/fetch_pipeline.dart:21-37`) injects `useWebViewFetch`/`cloudflareUrl` into `extra`; `HttpClient` then sends the HTTP request from a persistent headless `flutter_inappwebview` instance (`lib/data/remote/webview_fetcher_native.dart`) whose page-context `fetch()` reuses the real WebKit TLS fingerprint. `webview_fetcher_stub.dart` is the web/no-op fallback (conditional import in `webview_fetcher.dart`). The in-page fetch strips forbidden headers (User-Agent/Referer/Cookie/etc.) — the browser context supplies them, and `credentials:'include'` carries cookies.
- **Web**: `tools/cors_proxy.js` opt-in routes exact hosts in `CURL_IMPERSONATE_HOSTS` through curl-impersonate (real Chrome fingerprint) instead of Node's `https.request`. The `CURL_IMPERSONATE_HOSTS` default in `tools/run_web.sh` holds the host list — treat that assignment as the source of truth instead of duplicating hosts here (no line number on purpose: it drifts whenever the comment block above it changes). Requires `brew install lexiforest/tap/curl-impersonate`; wrapper defaults to `curl_chrome136` (override via `CURL_IMPERSONATE_BIN`). Note: not all wrappers pass — `curl_chrome124`/`131` get 403 on manga18, `116`/`136`/`142`/`146` get 200.
- Only main sites need this; image CDNs (e.g. `cdn.manga18.club`) usually serve 200 directly. Keep such sub-domains off the impersonate list / WebView-fetch path so images take the fast direct route.
