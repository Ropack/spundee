/// An error with a stable machine-readable [code], reported by the CLI as
/// `{"ok": false, "error": {"code": ..., "message": ...}}`.
///
/// Messages never contain the API key, the secret or the Authorization
/// header.
class InvestException implements Exception {
  InvestException(this.code, this.message);

  final String code;
  final String message;

  Map<String, Object?> toJson() => {'code': code, 'message': message};

  @override
  String toString() => 'InvestException($code): $message';
}
