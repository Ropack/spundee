import 'package:http/http.dart' as http;

import '../cli.dart';
import '../ledger.dart';
import '../token_store.dart';
import 'spendee_api.dart';
import 'spendee_ledger.dart';

/// [LedgerBackend] for Spendee.
class SpendeeBackend implements LedgerBackend {
  SpendeeBackend(this._http, this._store) : _auth = SpendeeAuth(_http, _store);

  final http.Client _http;
  final TokenStore _store;
  final SpendeeAuth _auth;

  @override
  String get tokenLocation => _store.location;

  @override
  Future<LedgerAccount> login(String email, String password) async {
    return _account(await _auth.signIn(email, password));
  }

  @override
  Future<LedgerAccount> loginWithRefreshToken(String refreshToken) async =>
      _account(await _auth.signInWithRefreshToken(refreshToken));

  @override
  Future<bool> hasStoredLogin() => _auth.hasStoredLogin();

  LedgerAccount _account(SpendeeSession session) => LedgerAccount(
    userId: session.userUuid,
    email: session.email,
    signInProvider: session.signInProvider,
  );

  @override
  Future<void> logout() => _auth.logout();

  @override
  Future<LedgerAdapter> open() async =>
      SpendeeLedger(FirestoreClient(_http, await _auth.session()));
}
