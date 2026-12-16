// The browser's sqlite (wasm, kept in IndexedDB); nothing outside it.
export 'web-database-factory-stub.dart'
    if (dart.library.js_interop) 'web-database-factory-web.dart';
