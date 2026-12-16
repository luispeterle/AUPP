import 'package:web/web.dart' as web;

/// Starts the app again, as a new process does on a device.
void reloadPage() => web.window.location.reload();

/// Leaves the app for [url], in the same tab.
void goToPage(String url) => web.window.location.replace(url);
