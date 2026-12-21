import 'package:flutter_test/flutter_test.dart';
import 'package:comic_reader/data/local/favorites_store.dart';
import 'package:comic_reader/data/local/local_storage.dart';
import 'package:comic_reader/data/local/settings_store.dart';
import 'package:comic_reader/data/sources/source_registry.dart';
import 'package:comic_reader/presentation/settings/bloc/settings_cubit.dart';

class _InMemoryLocalStorage implements LocalStorage {
  final Map<String, Map<String, dynamic>> _store = {};

  @override
  Future<Map<String, dynamic>?> read(String name) async {
    final value = _store[name];
    if (value == null) return null;
    return Map<String, dynamic>.from(value);
  }

  @override
  Future<void> write(String name, Map<String, dynamic> data) async {
    _store[name] = Map<String, dynamic>.from(data);
  }

  @override
  Future<void> delete(String name) async {
    _store.remove(name);
  }
}

void main() {
  group('DualPageMode & AppSettings dual-page / crop fields', () {
    test('DualPageMode exposes single, auto, dual in order', () {
      expect(DualPageMode.values, const [
        DualPageMode.single,
        DualPageMode.auto,
        DualPageMode.dual,
      ]);
    });

    test('defaults dualPageMode=single, dualPageCoverAlone=true, cropBorders=false', () {
      const settings = AppSettings();
      expect(settings.dualPageMode, DualPageMode.single);
      expect(settings.dualPageCoverAlone, isTrue);
      expect(settings.cropBorders, isFalse);
    });

    test('copyWith updates dualPageMode, dualPageCoverAlone, and cropBorders independently', () {
      const base = AppSettings();
      final updated = base.copyWith(
        dualPageMode: DualPageMode.auto,
        dualPageCoverAlone: false,
        cropBorders: true,
      );

      expect(updated.dualPageMode, DualPageMode.auto);
      expect(updated.dualPageCoverAlone, isFalse);
      expect(updated.cropBorders, isTrue);
      // Unmodified fields remain intact
      expect(updated.layoutMode, base.layoutMode);
      expect(updated.readingDirection, base.readingDirection);
    });

    test('props participates in value equality for new fields', () {
      const a = AppSettings(
        dualPageMode: DualPageMode.dual,
        dualPageCoverAlone: false,
        cropBorders: true,
      );
      const b = AppSettings(
        dualPageMode: DualPageMode.dual,
        dualPageCoverAlone: false,
        cropBorders: true,
      );
      expect(a, equals(b));
      expect(a.props, equals(b.props));

      expect(a.copyWith(dualPageMode: DualPageMode.auto), isNot(equals(a)));
      expect(a.copyWith(dualPageCoverAlone: true), isNot(equals(a)));
      expect(a.copyWith(cropBorders: false), isNot(equals(a)));
    });

    test('toJson / fromJson round-trip preserves all DualPageMode variants and booleans', () {
      for (final mode in DualPageMode.values) {
        final settings = AppSettings(
          dualPageMode: mode,
          dualPageCoverAlone: false,
          cropBorders: true,
        );
        final json = settings.toJson();
        expect(json['dualPageMode'], mode.name);
        expect(json['dualPageCoverAlone'], isFalse);
        expect(json['cropBorders'], isTrue);

        final restored = AppSettings.fromJson(json);
        expect(restored.dualPageMode, mode);
        expect(restored.dualPageCoverAlone, isFalse);
        expect(restored.cropBorders, isTrue);
      }
    });

    test('fromJson falls back safely on missing or invalid values', () {
      final fromEmpty = AppSettings.fromJson(<String, dynamic>{});
      expect(fromEmpty.dualPageMode, DualPageMode.single);
      expect(fromEmpty.dualPageCoverAlone, isTrue);
      expect(fromEmpty.cropBorders, isFalse);

      final fromInvalidEnum = AppSettings.fromJson(<String, dynamic>{
        'dualPageMode': 'not_a_valid_mode',
        'dualPageCoverAlone': 'not_a_bool',
        'cropBorders': 123,
      });
      expect(fromInvalidEnum.dualPageMode, DualPageMode.single);
      expect(fromInvalidEnum.dualPageCoverAlone, isTrue);
      expect(fromInvalidEnum.cropBorders, isFalse);

      final fromNonStringEnum = AppSettings.fromJson(<String, dynamic>{
        'dualPageMode': 99,
      });
      expect(fromNonStringEnum.dualPageMode, DualPageMode.single);
    });

    test('SettingsStore persists and reloads dual-page and crop settings', () async {
      final storage = _InMemoryLocalStorage();
      final writer = SettingsStore(storage: storage);
      await writer.save(
        const AppSettings(
          dualPageMode: DualPageMode.dual,
          dualPageCoverAlone: false,
          cropBorders: true,
        ),
      );

      final reader = SettingsStore(storage: storage);
      final loaded = await reader.load();
      expect(loaded.dualPageMode, DualPageMode.dual);
      expect(loaded.dualPageCoverAlone, isFalse);
      expect(loaded.cropBorders, isTrue);
    });
  });

  group('SettingsCubit dual-page and crop setters', () {
    late _InMemoryLocalStorage storage;
    late SettingsStore settingsStore;
    late SettingsCubit cubit;

    setUp(() {
      storage = _InMemoryLocalStorage();
      settingsStore = SettingsStore(storage: storage);
      cubit = SettingsCubit(
        settingsStore: settingsStore,
        localStorage: storage,
        sourceRegistry: SourceRegistry(),
        favoritesStore: FavoritesStore(storage: storage),
      );
    });

    tearDown(() async {
      await cubit.close();
    });

    test('setDualPageMode updates state and persists to SettingsStore', () async {
      await cubit.setDualPageMode(DualPageMode.auto);
      expect(cubit.state.settings.dualPageMode, DualPageMode.auto);

      await cubit.setDualPageMode(DualPageMode.dual);
      expect(cubit.state.settings.dualPageMode, DualPageMode.dual);

      final persisted = await SettingsStore(storage: storage).load();
      expect(persisted.dualPageMode, DualPageMode.dual);
    });

    test('setDualPageCoverAlone updates state and persists to SettingsStore', () async {
      await cubit.setDualPageCoverAlone(false);
      expect(cubit.state.settings.dualPageCoverAlone, isFalse);

      final persisted = await SettingsStore(storage: storage).load();
      expect(persisted.dualPageCoverAlone, isFalse);
    });

    test('setCropBorders updates state and persists to SettingsStore', () async {
      await cubit.setCropBorders(true);
      expect(cubit.state.settings.cropBorders, isTrue);

      final persisted = await SettingsStore(storage: storage).load();
      expect(persisted.cropBorders, isTrue);
    });
  });
}
