import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// One tab of the app at a time (they share one database), as WhatsApp: a
/// new tab asks; taking over sends the open one away.
const _name = 'aupp-aba';

/// Asks whether another tab holds the app (it answers within a moment).
Future<bool> otherTabOpen() async {
  final channel = web.BroadcastChannel(_name);
  var answered = false;
  channel.onmessage = ((web.MessageEvent e) {
    if (e.data.dartify() == 'aqui') answered = true;
  }).toJS;
  channel.postMessage('quem'.toJS);
  await Future<void>.delayed(const Duration(milliseconds: 400));
  channel.close();
  return answered;
}

/// This tab holds the app: it answers new tabs and leaves when one takes
/// over.
void holdTab() {
  final channel = web.BroadcastChannel(_name);
  channel.onmessage = ((web.MessageEvent e) {
    final message = e.data.dartify();
    if (message == 'quem') channel.postMessage('aqui'.toJS);
    if (message == 'assumir') web.window.location.replace('/outra-aba.html');
  }).toJS;
}

/// Sends the open tab away, then starts here.
Future<void> takeOver() async {
  final channel = web.BroadcastChannel(_name);
  channel.postMessage('assumir'.toJS);
  await Future<void>.delayed(const Duration(milliseconds: 600));
  channel.close();
  web.window.location.reload();
}
