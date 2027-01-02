import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'venera_models.dart';

/// Network authority is set by the host, never by a source script.
class VeneraNetworkPolicy {
  VeneraNetworkPolicy({this.allowedOrigin});

  String? allowedOrigin;

  static String? configuredOrigin(Object? input) {
    if (input is! String || input.trim().isEmpty) return null;
    final uri = Uri.tryParse(input.trim());
    if (uri == null || !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) {
      return null;
    }
    return uri.origin;
  }

  static bool _alwaysBlockedHost(String host) {
    final h = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    return h == 'localhost' || h.endsWith('.localhost');
  }

  // 0 = public, 1 = private LAN (may be explicitly granted), 2 = never allowed.
  static int addressKind(InternetAddress address) {
    final a = address.rawAddress;
    if (a.length == 4) {
      if (a[0] == 0 || a[0] == 127 || a[0] >= 224 ||
          (a[0] == 169 && a[1] == 254)) return 2;
      if (a[0] == 10 || (a[0] == 172 && a[1] >= 16 && a[1] <= 31) ||
          (a[0] == 192 && a[1] == 168)) return 1;
      // Carrier-grade NAT, benchmark, protocol assignments, documentation and reserved ranges.
      if ((a[0] == 100 && a[1] >= 64 && a[1] <= 127) ||
          (a[0] == 192 && a[1] == 0 && (a[2] == 0 || a[2] == 2)) ||
          (a[0] == 192 && a[1] == 88 && a[2] == 99) ||
          (a[0] == 198 && (a[1] == 18 || a[1] == 19)) ||
          (a[0] == 198 && a[1] == 51 && a[2] == 100) ||
          (a[0] == 203 && a[1] == 0 && a[2] == 113)) return 2;
      return 0;
    }
    if (a.length != 16) return 2;
    // IPv4-mapped / compatible addresses must not bypass the IPv4 policy.
    if (a.take(10).every((n) => n == 0) &&
        ((a[10] == 255 && a[11] == 255) || (a[10] == 0 && a[11] == 0))) {
      return addressKind(InternetAddress.fromRawAddress(a.sublist(12)));
    }
    if ((a[0] & 0xfe) == 0xfc) return 1; // ULA
    // Permit global unicast only; exclude transition and special-purpose ranges.
    if ((a[0] & 0xe0) != 0x20 ||
        (a[0] == 0x20 && a[1] == 0x02) ||
        (a[0] == 0x20 && a[1] == 0x01 && (a[2] < 2 || (a[2] == 0x0d && a[3] == 0xb8)))) return 2;
    return 0;
  }

  static InternetAddress? _literal(String host) => InternetAddress.tryParse(host.replaceAll(RegExp(r'^\[|\]$'), ''));

  static bool isBlockedHost(String host) {
    if (_alwaysBlockedHost(host)) return true;
    final address = _literal(host);
    return address != null && addressKind(address) != 0;
  }

  bool permitsAddress(Uri uri, InternetAddress address) {
    final kind = addressKind(address);
    return !_alwaysBlockedHost(uri.host) &&
        (kind == 0 || (kind == 1 && uri.origin == allowedOrigin));
  }

  Uri checkUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      throw const VeneraException('请求地址不合法：只允许 http/https，不能包含账号');
    }
    final address = _literal(uri.host);
    if (_alwaysBlockedHost(uri.host) || (address != null && !permitsAddress(uri, address))) {
      throw const VeneraException('请求地址被禁止：本机/保留地址或未经授权的局域网');
    }
    return uri;
  }

  /// Resolve at connection time, reject mixed unsafe DNS answers, and connect
  /// using a reviewed numeric address. HttpClient still verifies TLS against
  /// the original URI hostname. Direct connections avoid handing unvalidated
  /// DNS resolution to a proxy; VPN/TUN still acts at the OS routing layer.
  Dio createDio(BaseOptions options) {
    final dio = Dio(options);
    dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () {
      final client = HttpClient();
      client.findProxy = (_) => 'DIRECT';
      client.connectionFactory = (uri, proxyHost, proxyPort) async {
        checkUrl(uri.toString());
        if (proxyHost != null) throw const VeneraException('来源网络不允许代理重解析');
        final literal = _literal(uri.host);
        final addresses = literal == null
            ? await InternetAddress.lookup(uri.host)
            : [literal];
        if (addresses.isEmpty || addresses.any((a) => !permitsAddress(uri, a))) {
          throw const VeneraException('来源域名解析到未经授权的网络地址');
        }
        final address = addresses.firstWhere((a) => a.type == InternetAddressType.IPv4,
            orElse: () => addresses.first);
        return Socket.startConnect(address, uri.port);
      };
      return client;
    });
    return dio;
  }
}
