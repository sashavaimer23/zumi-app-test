import 'fresh_code_stub.dart' if (dart.library.js_interop) 'fresh_code_web.dart' as impl;

/// После обновления сайта у человека может остаться старый код приложения в кэше браузера,
/// а части (карта, кабинет, загрузка фото) уже новые — они не подходят друг к другу.
/// Тогда один раз перезагружаем страницу, чтобы взять свежий код, и сразу открываем то же место (?open=…).
/// Возвращает true, если перезагрузка началась.
bool reloadForFreshCode([String? open]) => impl.reloadForFreshCode(open);
