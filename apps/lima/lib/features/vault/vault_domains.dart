/// Web-site identity for the vault (Dart twin of android/.../autofill/DomainRules.kt; both are checked against
/// test/fixtures/autofill_domains.json so they never drift apart).
///
/// Two hosts are the same site only when their registrable domain (eTLD+1) is identical after IDN → punycode, so
/// "gооgle.com" (Cyrillic о) becomes "xn--ggle-55da.com" and never equals "google.com". Small bundled public-suffix
/// subset; anything else uses the default rule (last label = suffix). Unknown cases fail closed (null = matches nothing).
class VaultDomains {
  static const suffixes = {
    // Viet Nam
    'com.vn', 'net.vn', 'org.vn', 'edu.vn', 'gov.vn', 'int.vn', 'ac.vn', 'biz.vn', 'info.vn', 'name.vn', 'pro.vn',
    'health.vn', 'io.vn', 'id.vn',
    // UK, Australia, New Zealand, South Africa
    'co.uk', 'org.uk', 'me.uk', 'ac.uk', 'gov.uk', 'ltd.uk', 'plc.uk', 'net.uk',
    'com.au', 'net.au', 'org.au', 'edu.au', 'gov.au', 'id.au', 'asn.au',
    'co.nz', 'net.nz', 'org.nz', 'govt.nz', 'ac.nz', 'co.za', 'org.za', 'gov.za', 'ac.za',
    // Asia
    'co.jp', 'ne.jp', 'or.jp', 'ac.jp', 'go.jp', 'co.kr', 'or.kr', 'ne.kr', 'go.kr', 'ac.kr',
    'com.cn', 'net.cn', 'org.cn', 'gov.cn', 'edu.cn', 'com.hk', 'net.hk', 'org.hk', 'edu.hk', 'gov.hk',
    'com.tw', 'net.tw', 'org.tw', 'edu.tw', 'gov.tw', 'com.sg', 'net.sg', 'org.sg', 'edu.sg', 'gov.sg',
    'com.my', 'net.my', 'org.my', 'edu.my', 'gov.my', 'co.th', 'in.th', 'or.th', 'ac.th', 'go.th',
    'co.id', 'or.id', 'ac.id', 'go.id', 'web.id', 'my.id', 'com.ph', 'net.ph', 'org.ph', 'edu.ph', 'gov.ph',
    'co.in', 'net.in', 'org.in', 'firm.in', 'gen.in', 'ind.in', 'ac.in', 'edu.in', 'gov.in',
    'com.kh', 'edu.kh', 'gov.kh', 'com.la', 'edu.la', 'gov.la', 'com.mm', 'com.bd', 'com.pk', 'com.np', 'com.lk',
    // Americas, Europe, Middle East, Africa
    'com.br', 'net.br', 'org.br', 'gov.br', 'com.ar', 'com.mx', 'com.co', 'com.pe', 'com.ve', 'com.uy',
    'com.tr', 'gov.tr', 'com.ua', 'com.pl', 'com.ru', 'com.sa', 'com.eg', 'com.ng', 'co.ke', 'co.il', 'com.qa', 'co.ae',
    // shared hosting: every customer gets a subdomain
    'github.io', 'gitlab.io', 'blogspot.com', 'herokuapp.com', 'appspot.com', 'firebaseapp.com', 'web.app',
    'pages.dev', 'workers.dev', 'vercel.app', 'netlify.app', 'azurewebsites.net', 'cloudfront.net',
    's3.amazonaws.com', 'onrender.com', 'fly.dev', 'glitch.me', 'ngrok.io', 'ngrok-free.app', 'surge.sh',
    'wixsite.com', 'weebly.com', 'myshopify.com', 'carrd.co', 'repl.co', 'replit.app', 'translate.goog',
  };

  static final _ipv4 = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
  static final _label = RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$');

  /// "https://User@Accounts.Google.com:443/x" → "accounts.google.com"; IDN → punycode; null when not a host name.
  static String? normalizeHost(String? raw) {
    var s = raw?.trim().toLowerCase() ?? '';
    if (s.isEmpty) return null;
    final scheme = s.indexOf('://');
    if (scheme >= 0) s = s.substring(scheme + 3);
    s = _before(_before(_before(s, '/'), '?'), '#');
    final at = s.lastIndexOf('@');
    if (at >= 0) s = s.substring(at + 1);
    if (s.startsWith('[')) return null;
    s = _before(s, ':');
    while (s.endsWith('.')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.isEmpty || s.length > 253) return null;
    final labels = <String>[];
    for (final l in s.split('.')) {
      final a = _toAscii(l);
      if (a == null) return null;
      labels.add(a);
    }
    final ascii = labels.join('.');
    if (ascii.length > 253) return null;
    if (_ipv4.hasMatch(ascii)) return ascii;
    if (labels.any((l) => !_label.hasMatch(l))) return null;
    return ascii;
  }

  /// eTLD+1 ("accounts.google.com" → "google.com", "shop.abc.com.vn" → "abc.com.vn"); an IPv4 stays itself.
  static String? registrable(String? raw) {
    final h = normalizeHost(raw);
    if (h == null) return null;
    if (_ipv4.hasMatch(h)) return h;
    final labels = h.split('.');
    if (labels.length < 2) return null;
    for (var i = 0; i < labels.length; i++) {
      if (suffixes.contains(labels.sublist(i).join('.'))) return i == 0 ? null : labels.sublist(i - 1).join('.');
    }
    return labels.sublist(labels.length - 2).join('.');
  }

  static bool sameSite(String? a, String? b) {
    final ra = registrable(a);
    return ra != null && ra == registrable(b);
  }

  static String _before(String s, String c) {
    final i = s.indexOf(c);
    return i < 0 ? s : s.substring(0, i);
  }

  static String? _toAscii(String label) {
    if (label.isEmpty) return null;
    if (label.codeUnits.every((c) => c < 128)) return label;
    if (label.length > 63) return null;
    return 'xn--${punycode(label)}';
  }

  /// RFC 3492 punycode encoder (one label, already lowercased).
  static String punycode(String input) {
    const base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700;
    final cps = input.runes.toList();
    final out = StringBuffer();
    for (final c in cps) {
      if (c < 128) out.writeCharCode(c);
    }
    final b = out.length;
    var h = b;
    if (b > 0) out.write('-');
    var n = 128, delta = 0, bias = 72;
    String digit(int d) => String.fromCharCode(d < 26 ? 97 + d : 22 + d);
    int adapt(int d, int points, bool first) {
      d = first ? d ~/ damp : d ~/ 2;
      d += d ~/ points;
      var k = 0;
      while (d > ((base - tMin) * tMax) ~/ 2) {
        d ~/= base - tMin;
        k += base;
      }
      return k + ((base - tMin + 1) * d) ~/ (d + skew);
    }

    while (h < cps.length) {
      var m = 0x7fffffff;
      for (final c in cps) {
        if (c >= n && c < m) m = c;
      }
      delta += (m - n) * (h + 1);
      n = m;
      for (final c in cps) {
        if (c < n) delta++;
        if (c == n) {
          var q = delta;
          for (var k = base;; k += base) {
            final t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias);
            if (q < t) break;
            out.write(digit(t + (q - t) % (base - t)));
            q = (q - t) ~/ (base - t);
          }
          out.write(digit(q));
          bias = adapt(delta, h + 1, h == b);
          delta = 0;
          h++;
        }
      }
      delta++;
      n++;
    }
    return out.toString();
  }
}
