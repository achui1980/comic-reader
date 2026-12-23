import 'package:get_it/get_it.dart';
import 'package:comic_reader/presentation/common/login_dialog.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:comic_reader/data/remote/http_client.dart';
import 'package:comic_reader/data/remote/source_interceptor.dart';
import 'package:comic_reader/data/remote/source_network_router.dart';
import 'package:comic_reader/data/remote/cors_proxy_interceptor.dart';
import 'package:comic_reader/data/remote/cloudflare_interceptor.dart';
import 'package:comic_reader/data/remote/webview_fetcher.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/data/sources/copy_manga.dart';
import 'package:comic_reader/data/sources/manhuagui_mobile.dart';
import 'package:comic_reader/data/sources/jm_comic.dart';
import 'package:comic_reader/data/sources/nhentai.dart';
import 'package:comic_reader/data/sources/pica_comic.dart';
import 'package:comic_reader/data/sources/wnacg.dart';
import 'package:comic_reader/data/sources/ehentai.dart';
import 'package:comic_reader/data/sources/baozi_manga.dart';
import 'package:comic_reader/data/sources/wu55comic.dart';
import 'package:comic_reader/data/sources/goda_manga.dart';
import 'package:comic_reader/data/sources/ikan_manhua.dart';
import 'package:comic_reader/data/sources/komiic.dart';
import 'package:comic_reader/data/sources/hitomi.dart';
import 'package:comic_reader/data/sources/zaimanhua.dart';
import 'package:comic_reader/data/sources/hot_manga.dart';
import 'package:comic_reader/data/sources/jcomic.dart';
import 'package:comic_reader/data/sources/h_comic.dart';
import 'package:comic_reader/data/sources/manhuaren.dart';
import 'package:comic_reader/data/sources/jestful.dart';
import 'package:comic_reader/data/sources/mangabz.dart';
import 'package:comic_reader/data/sources/dongmanmanhua.dart';
import 'package:comic_reader/data/sources/webtoons.dart';
import 'package:comic_reader/data/sources/manga18_club.dart';
import 'package:comic_reader/data/sources/mangadex.dart';
import 'package:comic_reader/data/sources/comick.dart';
import 'package:comic_reader/data/sources/mgread.dart';
import 'package:comic_reader/data/sources/weeb_central.dart';
import 'package:comic_reader/data/sources/vymanga.dart';
import 'package:comic_reader/data/sources/mangago.dart';
import 'package:comic_reader/data/sources/hmjd9.dart';
import 'package:comic_reader/data/sources/mmero.dart';
import 'package:comic_reader/data/sources/haokan_manhua.dart';
import 'package:comic_reader/data/sources/bazuo.dart';
import 'package:comic_reader/data/sources/manga51.dart';
import 'package:comic_reader/data/sources/hanabi_manga.dart';
import 'package:comic_reader/data/sources/manwaye.dart';
import 'package:comic_reader/data/sources/mycomic.dart';
import 'package:comic_reader/data/sources/hongguo_manga.dart';
import 'package:comic_reader/data/repositories/manga_repository_impl.dart';
import 'package:comic_reader/domain/repositories/manga_repository.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/secure_store.dart';
import 'package:comic_reader/core/activation/activation_service.dart';
import 'package:comic_reader/core/ai/ai_config.dart';
import 'package:comic_reader/core/ai/ai_client.dart';
import 'package:comic_reader/core/ai/ai_service.dart';
import 'package:comic_reader/core/update/app_update_service.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/category_store.dart';
import 'package:comic_reader/data/local/reading_history_store.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/local/chapter_cache_service.dart';
import 'package:comic_reader/data/local/auth_store.dart';
import 'package:comic_reader/data/local/update_store.dart';
import 'package:comic_reader/data/local/ai_metadata_store.dart';
import 'package:comic_reader/data/local/work_group_store.dart';
import 'package:comic_reader/data/local/manga_reader_prefs_store.dart';
import 'package:comic_reader/data/local/library_update_service.dart';
import 'package:comic_reader/data/local/backup_service.dart';
import 'package:comic_reader/data/local/download_manager.dart';
import 'package:comic_reader/data/translation/manga_text_extractor.dart';
import 'package:comic_reader/data/translation/translation_cache_store.dart';
import 'package:comic_reader/data/translation/translation_model_manager.dart';
import 'package:comic_reader/data/translation/translation_pipeline.dart';

final getIt = GetIt.instance;

/// Configure all dependency injection bindings.
void configureDependencies() {
  // Local Storage
  getIt.registerLazySingleton<LocalStorage>(() => LocalStorage());
  getIt.registerLazySingleton<SecureStore>(() => SecureStore());
  getIt.registerLazySingleton<ActivationService>(
    () => ActivationService(secureStore: getIt<SecureStore>()),
  );
  getIt.registerLazySingleton<FavoritesStore>(
    () => FavoritesStore(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<ReadingHistoryStore>(
    () => ReadingHistoryStore(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<SettingsStore>(
    () => SettingsStore(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<ChapterCacheService>(
    () => ChapterCacheService(),
  );
  getIt.registerLazySingleton<AuthStore>(
    () => AuthStore(
      storage: getIt<LocalStorage>(),
    ),
  );
  getIt.registerLazySingleton<UpdateStore>(
    () => UpdateStore(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<BackupService>(
    () => BackupService(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<CategoryStore>(
    () => CategoryStore(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<AiMetadataStore>(
    () => AiMetadataStore(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<WorkGroupStore>(
    () => WorkGroupStore(storage: getIt<LocalStorage>()),
  );
  getIt.registerLazySingleton<MangaReaderPrefsStore>(
    () => MangaReaderPrefsStore(storage: getIt<LocalStorage>()),
  );

  // HTTP Client
  if (!getIt.isRegistered<SourceNetworkRouter>()) {
    getIt.registerSingleton<SourceNetworkRouter>(SourceNetworkRouter());
  }
  final sourceNetworkRouter = getIt<SourceNetworkRouter>();

  // WebView-based fetcher for Cloudflare JA3-bound sources (native only;
  // no-op stub on web). Registered so it can be warmed up / disposed elsewhere.
  final webViewFetcher = createWebViewFetcher();
  getIt.registerSingleton<WebViewFetcher>(webViewFetcher);

  final httpClient = HttpClient(webViewFetcher: webViewFetcher);
  httpClient.addInterceptor(SourceInterceptor());
  httpClient.addInterceptor(CloudflareDetectorInterceptor());
  if (kIsWeb) {
    httpClient.addInterceptor(
      CorsProxyInterceptor(router: sourceNetworkRouter),
    );
  }
  getIt.registerSingleton<HttpClient>(httpClient);

  // AI (BYOK — user brings their own API key; no first-party backend).
  getIt.registerLazySingleton<AiConfigStore>(
    () => AiConfigStore(
      storage: getIt<LocalStorage>(),
      secureStore: getIt<SecureStore>(),
    ),
  );
  getIt.registerLazySingleton<AiClient>(
    () => AiClient(httpClient: getIt<HttpClient>()),
  );
  getIt.registerLazySingleton<AiService>(
    () => AiService(
      client: getIt<AiClient>(),
      configStore: getIt<AiConfigStore>(),
    ),
  );

  // Manga translation pipeline (on-device YOLO+OCR detection, BYOK
  // translation via the AiClient registered above).
  getIt.registerLazySingleton<TranslationModelManager>(
    () => TranslationModelManager(),
  );
  getIt.registerLazySingleton<MangaTextExtractor>(
    () => NativeMangaTextExtractor(
      runtime: OnnxRuntime(),
      modelManager: getIt<TranslationModelManager>(),
    ),
  );
  getIt.registerLazySingleton<TranslationCacheStore>(
    () => TranslationCacheStore(),
  );
  getIt.registerLazySingleton<TranslationPipeline>(
    () => TranslationPipeline(
      extractor: getIt<MangaTextExtractor>(),
      aiClient: getIt<AiClient>(),
      configStore: getIt<AiConfigStore>(),
      cacheStore: getIt<TranslationCacheStore>(),
      modelManager: getIt<TranslationModelManager>(),
    ),
  );

  // Source Registry
  final registry = SourceRegistry();
  registry.register(ManhuaGuiMobile());
  registry.register(CopyManga());
  registry.register(JmComic());
  registry.register(NHentai());
  registry.register(PicaComic());
  registry.register(Wnacg());
  registry.register(EHentai());
  registry.register(BaoziManga());
  registry.register(Wu55Comic());
  registry.register(GodaManga());
  registry.register(IkanManhua());
  registry.register(Komiic());
  registry.register(Hitomi());
  registry.register(Zaimanhua());
  registry.register(HotManga());
  registry.register(JComic());
  registry.register(HComic());
  registry.register(ManhuarenSource());
  registry.register(Jestful());
  registry.register(Mangabz());
  registry.register(Dongmanmanhua());
  registry.register(WebtoonsSource());
  registry.register(Manga18Club());
  registry.register(MangaDexSource());
  registry.register(ComicKSource());
  registry.register(MgRead());
  registry.register(WeebCentral());
  registry.register(VyMangaSource());
  registry.register(Mangago());
  registry.register(Hmjd9());
  registry.register(MmeroSource());
  registry.register(HaokanManhua());
  registry.register(Bazuo());
  registry.register(Manga51());
  registry.register(HanabiManga());
  registry.register(Manwaye());
  registry.register(MyComic());
  registry.register(HongguoManga());
  getIt.registerSingleton<SourceRegistry>(registry);

  // Repository
  getIt.registerSingleton<MangaRepository>(
    MangaRepositoryImpl(
      httpClient: getIt<HttpClient>(),
      sourceRegistry: getIt<SourceRegistry>(),
      chapterCache: getIt<ChapterCacheService>(),
      reauthenticate: reloginAfterUnauthorized,
    ),
  );

  // Download Manager
  getIt.registerLazySingleton<DownloadManager>(
    () => DownloadManager(
      repository: getIt<MangaRepository>(),
      cacheService: getIt<ChapterCacheService>(),
      storage: getIt<LocalStorage>(),
    ),
  );

  // Library Update Service (full-library new-chapter checker)
  getIt.registerLazySingleton<LibraryUpdateService>(
    () => LibraryUpdateService(
      favoritesStore: getIt<FavoritesStore>(),
      updateStore: getIt<UpdateStore>(),
      repository: getIt<MangaRepository>(),
    ),
  );

  // App self-update checker (checks GitHub Releases for a newer version)
  getIt.registerLazySingleton<AppUpdateService>(
    () => AppUpdateService(
      httpClient: getIt<HttpClient>(),
      localStorage: getIt<LocalStorage>(),
    ),
  );
}
