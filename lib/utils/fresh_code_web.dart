import 'dart:js_interop';
import 'dart:js_interop_unsafe';

bool reloadForFreshCode([String? open]) {
  try {
    final storage = globalContext['localStorage'] as JSObject?;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = int.tryParse((storage?.callMethod<JSString?>('getItem'.toJS, 'zumi_fresh_reload'.toJS))?.toDart ?? '');
    // не чаще раза в 2 минуты — если не помогло, значит дело в интернете, а не в старом коде
    if (last != null && now - last < 120000) return false;
    storage?.callMethod<JSAny?>('setItem'.toJS, 'zumi_fresh_reload'.toJS, '$now'.toJS);
    final loc = globalContext['location'] as JSObject;
    final url = open == null ? '/?app=1' : '/?app=1&open=$open';
    loc.callMethod<JSAny?>('replace'.toJS, url.toJS);
    return true;
  } catch (_) {
    return false;
  }
}
