/// Что включено в Zumi сейчас. Значения приходят с сервера при запуске (app_flags),
/// владелец меняет их в кабинете — без обновления приложения.
class Features {
  Features._();

  /// Продвижение объявлений агентов (кампании, «Promote», платные места).
  /// Выключено до запуска платных функций — включается в кабинете владельца → Ads.
  static bool promotion = false;

  /// Рекламные баннеры (главная, лента, страница объявления) и шаблон «Your ad here».
  /// Выключено, пока Zumi полностью бесплатный — включается в кабинете владельца → Ads.
  static bool ads = false;

  /// Кнопка «Continue with Facebook» — включаем, когда Facebook включён в Supabase (Authentication → Providers)
  static bool facebookLogin = false; // включить после подтверждения компании в Meta (приложение «Zumi» для входа)

  /// Номер WhatsApp Zumi для подтверждения телефона (цифры с кодом страны).
  /// null — подтверждение через WhatsApp ещё не подключено (используется старый экран с кодом).
  static String? waVerifyNumber;

  /// 048: номер Zumi для подтверждения по SMS (человек сам отправляет SMS). null — кнопки SMS нет.
  static String? smsVerifyNumber;

  /// 050: тестовый код 123456 включён (null — база ещё без 050, считаем «включён»)
  static bool otpTest = true;

  /// Стоп-слова чата (меняются в Admin → Risk): при них арендатор видит баннер «не платите заранее»
  static List<String> chatStopWords = const [];

  /// Умная подстройка «For you» (выключатель на сервере: app_settings 'personalize')
  static bool personalize = false;

  /// Человек сам выключил подстройку на этом устройстве (Profile → Recommendations)
  static bool personalizeOff = false;

  /// Платные функции (бусты, доп. места, тарифы). Владелец включает в кабинете → Payments.
  /// Покупки — только на сайте: в приложениях Android/iPhone о покупках не говорим (правила магазинов).
  static bool billing = false;

  /// Раздел «Rooms & budget» (комнаты, boys' quarters, bedsitters). Пока выключен — видит только команда.
  static bool rooms = false;

  /// Просмотры и статистика объявлений (у объявления, в «Мои объявления», в каталоге агента).
  /// На старте людей мало — маленькие цифры отпугивают. Команда видит статистику в кабинете всегда.
  /// Включить, когда трафик вырастет: true.
  static bool showStats = false;
}
