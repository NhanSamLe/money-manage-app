/// Inline Vietnamese validation for LiMa's forms (one short sentence, no examples). Null = valid.
String? validateEmail(String v) {
  final t = v.trim();
  if (t.isEmpty) return 'Bạn chưa nhập email';
  if (t.length > 254 || !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(t)) return 'Email chưa đúng định dạng';
  return null;
}

/// Password typed to sign in (rules of the account apply on the server).
String? validatePassword(String v) => v.isEmpty ? 'Bạn chưa nhập mật khẩu' : (v.length < 6 ? 'Mật khẩu có ít nhất 6 ký tự' : null);

/// Current password for a re-check (any non-empty value).
String? validateCurrentPassword(String v) => v.isEmpty ? 'Bạn chưa nhập mật khẩu hiện tại' : null;

/// New password, same rule as MoMa: 8 to 72 characters with both letters and digits.
String? validateNewPassword(String v) {
  if (v.isEmpty) return 'Bạn chưa nhập mật khẩu mới';
  if (v.length < 8) return 'Mật khẩu có ít nhất 8 ký tự';
  if (v.length > 72) return 'Mật khẩu tối đa 72 ký tự';
  if (!RegExp(r'\p{L}', unicode: true).hasMatch(v) || !RegExp(r'\d').hasMatch(v)) return 'Mật khẩu cần có cả chữ và số';
  return null;
}

String? validateSame(String v, String other) => v.isEmpty ? 'Bạn chưa nhập lại mật khẩu' : (v == other ? null : 'Mật khẩu nhập lại chưa khớp');

/// Emailed one-time code: 6 to 8 digits.
String? validateOtp(String v) {
  final t = v.trim();
  if (t.isEmpty) return 'Bạn chưa nhập mã xác nhận';
  if (!RegExp(r'^\d{6,8}$').hasMatch(t)) return 'Mã xác nhận gồm 6 đến 8 chữ số';
  return null;
}

/// Display name: 2 to 80 characters with at least one letter (same as MoMa).
String? validateDisplayName(String v) {
  final t = v.trim();
  if (t.isEmpty) return 'Bạn chưa nhập tên hiển thị';
  if (t.length < 2) return 'Tên có ít nhất 2 ký tự';
  if (t.length > 80) return 'Tên tối đa 80 ký tự';
  if (!RegExp(r'\p{L}', unicode: true).hasMatch(t)) return 'Tên cần có chữ cái';
  return null;
}
