import 'package:comic_reader/data/hongguo/hongguo_key_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> challenge() => {
  'code': 0,
  'data': {
    'crypt_status': 2,
    'compress_status': 0,
    'text_type': 1,
    'content': 'blocked',
  },
};

Map<String, dynamic> encrypted(int version) => {
  'code': 0,
  'data': {
    'crypt_status': 0,
    'compress_status': 0,
    'text_type': 1,
    'key_version': version,
    'content': 'ciphertext',
  },
};

void main() {
  test('registers once and refetches only a matching version', () async {
    var fetches = 0;
    var registrations = 0;
    final recovery = HongguoKeyRecovery();
    final result = await recovery.fetch(
      () async => ++fetches == 1 ? challenge() : encrypted(42),
      () async {
        registrations++;
        return 42;
      },
    );
    expect(result['data']['key_version'], 42);
    expect(fetches, 2);
    expect(registrations, 1);
  });

  test('does not register for an unknown challenge shape', () async {
    var registrations = 0;
    final response = challenge();
    (response['data'] as Map<String, dynamic>)['key_version'] = 1;
    final result = await HongguoKeyRecovery().fetch(
      () async => response,
      () async => ++registrations,
    );
    expect(result, same(response));
    expect(registrations, 0);
  });

  test(
    'rejects a refreshed key version that differs from registration',
    () async {
      var fetches = 0;
      await expectLater(
        HongguoKeyRecovery().fetch(
          () async => ++fetches == 1 ? challenge() : encrypted(43),
          () async => 42,
        ),
        throwsFormatException,
      );
      expect(fetches, 2);
    },
  );

  test('does not retry a registration with an ambiguous failure', () async {
    var registrations = 0;
    final recovery = HongguoKeyRecovery();
    Future<int> register() async {
      registrations++;
      throw StateError('uncertain');
    }

    await expectLater(
      recovery.fetch(() async => challenge(), register),
      throwsStateError,
    );
    await expectLater(
      recovery.fetch(() async => challenge(), register),
      throwsStateError,
    );
    expect(registrations, 1);
  });

  test(
    'does not repeat registration when challenge persists after a POST',
    () async {
      var registrations = 0;
      await expectLater(
        HongguoKeyRecovery().fetch(() async => challenge(), () async {
          registrations++;
          return 42;
        }),
        throwsFormatException,
      );
      expect(registrations, 1);
    },
  );

  test('already encrypted chapters do not register', () async {
    var registrations = 0;
    final response = encrypted(42);
    final result = await HongguoKeyRecovery().fetch(
      () async => response,
      () async => ++registrations,
    );
    expect(result, same(response));
    expect(registrations, 0);
  });
}
