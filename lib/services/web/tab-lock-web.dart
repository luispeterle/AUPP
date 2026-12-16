import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// This tab takes the app: the others that are open go to a page that says
/// so and stop (they share one database and would sync over each other).
void claimTab() {
  final channel = web.BroadcastChannel('aupp-aba');
  channel.onmessage = ((web.MessageEvent _) {
    web.window.location.replace('/outra-aba.html');
  }).toJS;
  channel.postMessage('nova'.toJS);
}
