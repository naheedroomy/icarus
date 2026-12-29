import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Updates the browser's hash URL in place (e.g. `#/strategy-view/haven/...`)
/// without pushing duplicate history entries or reloading the page.
void syncWebHashRoute(String routePath) {
  final normalized = routePath.startsWith('/') ? routePath : '/$routePath';
  final targetHash = '#$normalized';
  final location = globalContext.getProperty<JSObject?>('location'.toJS);
  final history = globalContext.getProperty<JSObject?>('history'.toJS);
  if (location == null || history == null) return;
  final currentHash = location.getProperty<JSString?>('hash'.toJS)?.toDart;
  if (currentHash == targetHash) return;
  final state = history.getProperty<JSAny?>('state'.toJS);
  history.callMethod<JSAny?>(
    'replaceState'.toJS,
    state,
    ''.toJS,
    targetHash.toJS,
  );
}
