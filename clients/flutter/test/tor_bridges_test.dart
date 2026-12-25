import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:twopchat_preview/messenger/tor_bridges.dart';
import 'package:twopchat_preview/profile/preview_profile.dart';

const _print = 'D9A82D2F9C2F65A18407B1D2B764F130847F8B5D';

void main() {
  test('built-in bridges pass the same check as pasted ones', () {
    for (final mode in [TorBridgeMode.obfs4, TorBridgeMode.snowflake]) {
      final lines = torBridgeLines((mode: mode, custom: const []));
      expect(lines, isNotEmpty);
      expect(parseTorBridges(lines.join('\n')), lines);
      final config = torBridgeConfig(lines, 'lyrebird');
      expect(config.take(2), [
        'UseBridges 1',
        'ClientTransportPlugin ${mode.name} exec lyrebird',
      ]);
    }
    expect(torBridgeConfig(const [], 'lyrebird'), isEmpty);
  });

  test('automatic choice offers every built-in bridge, never none', () {
    List<String> lines(TorBridgeMode mode) =>
        torBridgeLines((mode: mode, custom: const []));
    final auto = lines(TorBridgeMode.auto);
    expect(auto, [
      ...lines(TorBridgeMode.obfs4),
      ...lines(TorBridgeMode.snowflake),
    ]);
    expect(parseTorBridges(auto.join('\n')), auto);
    expect(
      torBridgeConfig(auto, 'lyrebird')[1],
      'ClientTransportPlugin obfs4,snowflake exec lyrebird',
    );
  });

  test('names the wrong line', () {
    expect(
      () => parseTorBridges(
        'obfs4 1.2.3.4:443 $_print cert=a\n\nobfs4 1.2.3.4:443 $_print',
      ),
      throwsA(isFormatException.having((error) => error.offset, 'line', 3)),
    );
  });

  test('normalizes pasted lines', () {
    expect(
      parseTorBridges(
        '\n Bridge OBFS4  1.2.3.4:443 $_print cert=abc iat-mode=0 \n\n'
        'webtunnel [2001:db8::1]:443 $_print url=https://example.org/x',
      ),
      [
        'obfs4 1.2.3.4:443 $_print cert=abc iat-mode=0',
        'webtunnel [2001:db8::1]:443 $_print url=https://example.org/x',
      ],
    );
  });

  test('refuses anything that is not a bridge', () {
    for (final line in [
      'SocksPort 0.0.0.0:9050',
      'obfs4 1.2.3.4:443 $_print',
      'obfs4 1.2.3.4:0 $_print cert=a',
      'obfs4 1.2.3.4:443 short cert=a',
      'obfs4 1.2.3.4:443 $_print cert=a # comment',
      'obfs4 1.2.3.4:443 $_print cert=a\u0000b',
      'obfs4 1.2.3.4:443 $_print cert=a\\',
      'obfs4 1.2.3.4:443 $_print cert="a"',
      'obfs4 1.2.3.4:443 $_print cert=a\rExitRelay 1',
      'meek_lite 1.2.3.4:443 $_print url=https://a',
      'snowflake 1.2.3.4:80 $_print url=http://a fronts=b ice=c',
      'webtunnel 1.2.3.4:443 $_print url=http://a',
    ]) {
      expect(() => parseTorBridges(line), throwsFormatException, reason: line);
    }
    expect(
      () => parseTorBridges(
        List.filled(21, 'obfs4 1.2.3.4:443 $_print cert=a').join('\n'),
      ),
      throwsFormatException,
    );
  });

  test('a changed settings file cannot inject configuration', () async {
    final directory = await Directory.systemTemp.createTemp('2pchat-bridges-');
    addTearDown(() => directory.delete(recursive: true));
    final store = TorBridgeStore(_TestProfile(directory));
    expect(await store.load(), noTorBridges);
    final line = 'obfs4 1.2.3.4:443 $_print cert=a';
    await store.save((mode: TorBridgeMode.custom, custom: [line]));
    final loaded = await store.load();
    expect(loaded.mode, TorBridgeMode.custom);
    expect(loaded.custom, [line]);
    await File(
      '${directory.path}/tor-bridges.json',
    ).writeAsString('{"mode":"custom","custom":["$line\\nControlPort 9051"]}');
    await expectLater(store.load(), throwsFormatException);
    expect(
      () => torBridgeLines((mode: TorBridgeMode.custom, custom: const [])),
      throwsFormatException,
    );
  });
}

class _TestProfile extends PreviewProfile {
  const _TestProfile(this.folder);

  final Directory folder;

  @override
  Future<Directory> directory() async => folder;
}
