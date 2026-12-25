import 'package:firebase_auth/firebase_auth.dart';

import 'group_service.dart';
import 'sync_service.dart';

/// Deletes the signed-in account and everything stored for it: groups they
/// own, their messages in other groups, all synced data, the login itself and
/// what is on this device. Other devices notice and clean up too
/// (see [SyncService.accountDeleted]).
///
/// Safe to run again if it stops halfway, e.g. when the connection drops.
Future<void> deleteAccount(SyncService sync, GroupService groups, {String? password}) async {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null) return;
  // First, so a wrong password deletes nothing. Firebase also refuses to
  // delete a login that signed in long ago.
  if (!user.isAnonymous) {
    await user.reauthenticateWithCredential(EmailAuthProvider.credential(email: user.email!, password: password ?? ''));
    await groups.leaveAll();
  }
  await finishDeletingAccount(sync, user);
}

/// The part after leaving groups; also run on start-up when a deletion was cut
/// short, and on the account's other devices.
Future<void> finishDeletingAccount(SyncService sync, User user) async {
  await sync.deleteCloudData(user.uid);
  try {
    await user.delete();
  } on FirebaseAuthException catch (e) {
    // Offline: stop here, it can be tried again. Otherwise the login is gone
    // already, or it is a guest's, which has nothing personal in it.
    if (e.code == 'network-request-failed') rethrow;
  }
  await sync.forgetUser(user.uid);
  await FirebaseAuth.instance.signOut();
}
