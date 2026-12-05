import 'dart:typed_data';

import '../models/models.dart';

/// Единый интерфейс данных. Две реализации:
///  - SupabaseRepository — настоящий сервер;
///  - DemoRepository — всё в памяти, чтобы приложение работало без сервера.
abstract class Repository {
  /// 047: нажали важную кнопку (считаем; без ожидания, ошибки не мешают человеку)
  void trackClick(String kind, {String? target});
  // ---------- команда готовит объявления за агента (044) и «забрать профиль» (045) ----------
  Future<String> adminCreateDraft(DraftTarget t, ListingDraft d);
  Future<List<ImportRowResult>> adminImportDrafts(DraftTarget t, List<Map<String, dynamic>> rows);
  /// фото к подготовленному командой черновику (заменяет прежние); возвращает сколько сохранено
  Future<int> adminSetDraftPhotos(String propertyId, List<PickedPhoto> photos);
  Future<String> publishPrepared(String id);
  Future<List<AgentInvite>> adminInvites();
  Future<(String, String)> adminCreateInvite(String name, String? agency, String phone);
  Future<String> adminInviteNewLink(String id);
  Future<void> adminCancelInvite(String id);
  Future<Map<String, dynamic>> claimProfileInfo(String token);
  Future<int> claimProfile(String token);

  // ---------- умная подстройка («For you», миграция 043) ----------
  /// kind: view | save | contact | search | goal. Никогда не бросает ошибок.
  Future<void> trackInterest(String kind, {String? propertyId, Map<String, dynamic>? filters});
  Future<List<Recommended>> recommendForMe({int limit = 12});
  Future<Map<String, dynamic>> myInterests();
  Future<void> mergeDeviceInterests();
  Future<void> resetInterests();
  Future<void> setPersonalize(bool on);

  bool get isDemo;

  // --- авторизация
  AppUser? get currentUser;
  Stream<AppUser?> get userChanges;
  Future<void> signIn({required String email, required String password});
  Future<void> signUp({
    required String email,
    required String password,
    required String fullName,
    required String phone,
    required String role,
    bool termsAccepted = true,
    String? licenceNo, // агент может сразу указать номер ZIEA
    bool marketing = false, // согласие на новости и предложения (по умолчанию нет)
    String? agencyName, // role == 'agency': агент + агентство сразу
    String? firmLicenceNo,
  });
  Future<void> signOut();

  /// Вход через Google (на сайте — переход на страницу Google и обратно)
  Future<void> signInWithGoogle();

  /// Вход через Facebook (так же, как Google)
  Future<void> signInWithFacebook();

  /// После первого входа через Google: роль, имя, телефон, лицензия, согласие (один раз)
  Future<void> completeSignup({
    required String role,
    required String fullName,
    required String phone,
    String? licenceNo,
    required bool termsAccepted,
    bool marketing = false,
  });

  /// Ещё раз отправить письмо «подтвердите почту»
  Future<void> resendConfirmation(String email);

  /// Новости и предложения Zumi: channel = 'email' | 'whatsapp', включить / выключить (Settings)
  Future<void> setMarketing(String channel, bool on);

  /// Перечитать свой профиль с сервера (статусы проверок могли измениться)
  Future<void> refreshUser();

  /// Забыли пароль: код из письма → новый пароль
  Future<void> sendPasswordReset(String email);
  Future<void> resetPasswordWithCode({required String email, required String code, required String newPassword});

  /// Сменить пароль (пользователь вошёл)
  Future<void> changePassword(String newPassword);

  /// Удалить аккаунт и все данные (объявления, фото, чаты)
  Future<void> deleteAccount();

  // --- справочники и поиск
  Future<List<Area>> areas();
  /// Поиск порциями: limit объявлений начиная с offset
  Future<List<Property>> search(SearchFilters f, {int limit = 30, int offset = 0});

  /// Сколько всего объявлений подходит под фильтры
  Future<int> countListings(SearchFilters f);

  /// Цены подходящих объявлений — для гистограммы в фильтрах (только числа, это лёгкий запрос)
  Future<List<double>> priceSamples(SearchFilters f);

  /// Количество объявлений по районам
  Future<Map<int, int>> areaCounts();

  /// Самые просматриваемые
  Future<List<Property>> popular({String city = 'Lusaka', int limit = 8});

  Future<Property?> getProperty(String id);
  Future<List<Property>> byIds(List<String> ids);
  /// Просмотр объявления: сервер считает одного человека один раз в день, автора — не считает
  Future<void> incrementViews(String id);

  /// Цены похожих объявлений в районе (для подсказки в мастере)
  Future<PriceStats> areaPriceStats({
    required int areaId,
    required DealType deal,
    required PropertyType type,
    int? bedrooms,
    String? rentPeriod,
    String currency = 'ZMW',
    String? excludeId,
  });

  /// Статистика и советы по своим объявлениям (Мои объявления)
  Future<Map<String, ListingStats>> myListingAdvice();

  // --- избранное (на сервере, если пользователь вошёл)
  Future<Set<String>> favoriteIds();
  Future<void> setFavorite(String propertyId, bool value);

  // --- мои объявления
  Future<Quota> myQuota();
  Future<List<Property>> myListings();
  Future<Property> createListing(ListingDraft d);
  Future<Property> updateListing(String id, ListingDraft d);
  Future<void> setListingStatus(String id, String status);
  Future<void> deleteListing(String id);

  // --- ZumiCheck: доверие и жалобы
  /// Пожаловаться на объявление (мошенничество, предоплата и т.п.)
  Future<void> reportListing(String propertyId, String reason, String? details);

  /// Обновить профиль (имя, агентство, «о себе», рабочий WhatsApp)
  Future<void> updateProfile({
    String? fullName,
    String? agencyName,
    String? bio,
    String? whatsapp,
    String? contactMode, // 'phone' | 'chat'
  });

  /// Фото профиля
  Future<void> uploadAvatar(PickedPhoto photo);

  /// Публичная страница человека и его объявления
  Future<PublicProfile?> publicProfile(String userId);
  Future<List<Property>> listingsBy(String userId);

  /// Агент: номер регистрации ZIEA (сверяет команда Zumi)
  Future<void> submitAgentLicence(String licenceNo);

  /// Код подтверждения: channel = whatsapp | sms | email. Возвращает true в тестовом режиме (код 123456).
  /// Значок «телефон подтверждён» — только за WhatsApp или SMS.
  Future<bool> sendCode(String channel, String destination);
  Future<void> verifyCode(String channel, String destination, String code);

  /// Номер автора объявления: выдаёт сервер (вход + подтверждённый телефон, до 15 в сутки)
  Future<String> revealPhone(String propertyId);

  /// WhatsApp агента (страница агента): те же правила и тот же лимит, что у номера
  Future<String> revealAgentWhatsapp(String agentId);

  /// Номер из своего объявления (для правки)
  Future<String?> myListingPhone(String propertyId);

  /// Автор подтверждает, что объект ещё доступен
  Future<void> confirmListing(String propertyId);

  /// «Ещё доступно?»: да — подтвердить, нет — отметить сданным / проданным (уходит в «Скрытые»)
  Future<void> answerStillAvailable(String propertyId, bool available);

  /// Сколько моих объявлений ждут ответа «ещё доступно?»
  Future<int> listingsToConfirm();

  /// Что включено сейчас (продвижение и т.п.) — {'promotion': bool}
  Future<Map<String, dynamic>> appFlags();

  // ---------- платные функции ----------
  /// Прайс-лист (all — вместе с выключенными позициями, для кабинета владельца)
  Future<List<PriceItem>> priceList({bool all = false});

  /// Мой тариф, бусты в запасе, доп. места
  Future<BillingInfo> myBilling();

  /// Оформить заказ (буст и Featured — для своего объявления). Возвращает заказ с кодом для оплаты.
  Future<OrderInfo> createOrder(String itemCode, {String? propertyId, String? phone});

  Future<List<OrderInfo>> myOrders();
  Future<void> cancelOrder(String orderId);

  /// Поднять объявление бустом из запаса (пакет или тариф)
  Future<void> useBoostCredit(String propertyId);

  // кабинет владельца
  Future<BillingStatus> billingStatus();
  Future<void> setBillingEnabled(bool on);
  Future<void> setPaymentInfo(String text);
  Future<void> setPrice(String code, double amount, bool active);
  Future<List<OrderInfo>> adminOrders({String? status});

  /// status: paid (оплата получена) | cancelled | refunded | retry (повторить включение услуги)
  Future<void> adminMarkOrder(String orderId, String status, {String? note});

  /// Подтверждение через WhatsApp: одноразовый код и номер Zumi, куда его отправить
  Future<({String code, String number})> startWhatsAppVerification();
  /// 048: один код для WhatsApp и SMS (человек сам отправляет его на номер Zumi)
  Future<({String code, String? waNumber, String? smsNumber})> startPhoneCode({String? via});
  /// 050: чем закончилось подтверждение: waiting | ok | taken | expired
  Future<String> phoneCodeStatus(String code);
  /// 050: вход без пароля — человек отправляет код со своего номера (WhatsApp)
  Future<({String code, String secret, String? waNumber, String? smsNumber})> startPhoneLogin(String via,
      {String purpose = 'login'});
  /// 051: «забрать профиль» одним шагом — почта + WhatsApp с номера из приглашения; вход сразу
  Future<int> claimSignup({required String token, required String code, required String secret,
      required String email, required String fullName});
  /// 052: регистрация через WhatsApp без пароля; true — у номера уже был аккаунт (просто вошли в него)
  Future<bool> phoneSignup({required String code, required String secret, required String email,
      required String fullName, required String role, String? agencyName, bool marketing = false});
  /// 051: почта на подтверждении (карточка в профиле)
  Future<({bool pending, String? email})> myEmailCheck();
  Future<String> sendEmailCheck();
  /// ok | expired | invalid
  Future<String> confirmEmailCheck(String token);
  /// waiting | ok | no_account | sms_off | expired
  Future<String> phoneLoginStatus(String code, String secret);
  /// войти (после «ok»)
  Future<void> finishPhoneLogin(String code, String secret);

  /// Отзыв о приложении: оценка 1–5, что не работает, комментарий
  Future<void> sendAppFeedback({required int rating, required List<String> issues, String? comment});

  /// Кабинет разработчика (только владелец): отзывы о приложении за N дней
  Future<AppFeedbackReport> ownerAppFeedback(int days);

  /// Продвижение: включено ли и сколько кампаний сейчас идёт; включить / выключить (только владелец)
  Future<(bool, int)> promotionStatus();
  Future<void> setPromotionEnabled(bool on);

  /// Рекламные баннеры: включены ли и сколько баннеров сейчас идёт; включить / выключить (только владелец)
  Future<(bool, int)> adsStatus();
  Future<void> setAdsEnabled(bool on);

  /// Раздел «Rooms & budget»: включён ли и сколько комнат сейчас в поиске; включить / выключить (только владелец)
  Future<(bool, int)> roomsStatus();
  Future<void> setRoomsEnabled(bool on);

  // --- поддержка (пользователь)
  Future<List<SupportTicket>> myTickets();
  Future<String> openTicket({
    required String category,
    required String subject,
    required String message,
    String? helpArticleId, // обращение из статьи помощи, которая не помогла
  });
  Stream<List<SupportMessage>> ticketMessages(String ticketId);
  Future<void> sendTicketMessage(String ticketId, String body, {bool asStaff = false});

  // --- отзывы об авторах
  Future<List<Review>> reviewsAbout(String userId);
  Future<Rating> ratingOf(String userId);
  Future<void> writeReview({required String targetId, required int rating, String? body, String? propertyId});
  Future<void> flagReview(String reviewId);

  // --- кабинет команды Zumi (только role = admin)
  Future<AdminStats> adminStats();
  Future<List<AccountItem>> adminAccounts({bool onlyNew = true});
  Future<void> adminReviewAccount(String userId, String action, {String? note});
  Future<List<LicenceItem>> adminLicenceQueue();
  Future<void> adminReviewLicence(String userId, bool approve, {String? note});
  Future<List<ReportItem>> adminReports({bool onlyNew = true});

  /// Собственник сам становится агентом (обратно — только через команду)
  Future<void> becomeAgent({String? licenceNo});

  /// Команда: сменить тип аккаунта по почте ('owner' | 'agent'), вернуть «owner → agent»
  Future<String> adminSetAccountType(String email, String type);

  // ---------- агентства ----------
  Future<String> createAgency({required String name, String? firmLicenceNo, String? phone});
  Future<void> updateAgency({required String name, String? firmLicenceNo, String? phone, String? about});
  Future<AgencyPage?> agencyPage(String agencyId);
  Future<List<Property>> agencyListings(AgencyPage a);
  Future<String> agencyInvite();
  Future<AgencyInviteInfo?> agencyInviteInfo(String code);

  /// Каталог агента: адрес, «о себе», районы, показ WhatsApp, просмотры (038)
  Future<CatalogInfo> myCatalog();

  /// «Пригласить друга» (041)
  Future<InviteInfo> myInvite();

  /// Защита от мошенников (042)
  Future<List<AlsoOffered>> alsoOffered(String propertyId);
  Future<bool> conversationWarning(String conversationId);
  Future<List<RiskItem>> adminRiskList();
  Future<void> adminRiskAction(String propertyId, String action, {String? note});
  Future<RiskSettings> adminRiskSettings();
  Future<void> adminSetRiskSettings(Map<String, num> config, String stopWords);
  Future<int> adminRiskRecalc();
  Future<bool> claimInvite(String code);
  Future<String> setMyCatalog({required String slug, String? bio, String? areas, required bool publicContact});
  Future<String> joinAgency(String code);
  Future<void> leaveAgency();
  Future<void> agencyRemoveMember(String userId);
  Future<List<AgencyAdminItem>> adminAgencies();
  Future<void> adminVerifyAgency(String agencyId, bool ok);

  /// «Собственники», похожие на агентов: объекты в 3+ районах, 4+ объявления или жалобы «это агент»
  Future<List<SuspectOwner>> adminSuspectOwners();
  Future<void> adminResolveReport(String id, String action, {String? note});
  Future<void> adminRestoreListing(String propertyId);
  Future<List<SupportTicket>> adminTickets({String? status});
  Future<void> adminSetTicketStatus(String id, String status);
  Future<List<Review>> adminReviews({bool flaggedOnly = false});
  Future<void> adminModerateReview(String id, String action, {String? reply});
  Future<List<AuditEntry>> adminAudit();

  // --- продвижение (кабинет агента)
  Future<List<Campaign>> myCampaigns();
  Future<Campaign> createCampaign(CampaignDraft d);
  Future<void> setCampaignStatus(String id, String status);
  Future<CampaignStats> campaignStats(String id);

  /// Идущие сегодня кампании для места показа + их объявления
  Future<List<(Campaign, Property)>> liveCampaigns(String placement, {SearchFilters? filters});

  /// Показ или клик (для статистики)
  Future<void> logCampaignEvent(String campaignId, String kind);

  // --- реклама (баннеры)
  Future<List<Ad>> liveAds(String placement);
  Future<void> logAdEvent(String adId, String kind);

  // --- кабинет команды: реклама, проверка объявлений, номера, бесплатное продвижение
  Future<List<Ad>> adminAds();
  Future<Ad> adminSaveAd(AdDraft d, {required bool launch});
  Future<void> adminSetAdStatus(String id, String status);
  Future<CampaignStats> adStats(String id);
  Future<List<Property>> adminPendingListings();
  Future<void> adminReviewListing(String id, bool approve, {String? note});
  /// 046: свежие объявления в поиске, которые команда ещё не смотрела
  Future<List<Property>> adminNewListings({int days = 14});
  Future<void> adminCheckListing(String id);
  Future<List<PhoneWatcher>> adminPhoneWatchers({int days = 7});
  Future<List<Property>> adminAgentListings(String agentId);
  Future<void> adminGrantPromotion(String agentId, String propertyId, int days, {String placement = 'search_top'});
  /// Продвижение со своей картинкой, названием или ссылкой — ждёт проверки
  Future<List<(Campaign, Property?)>> adminPendingCampaigns();
  Future<void> adminReviewCampaign(String id, bool approve, {String? note});
  /// Тестовый режим кодов (123456 подходит всем) — включить/выключить
  Future<void> adminSetOtpTestMode(bool on);
  /// Агент публикует объявления только после проверки лицензии ZIEA — включить/выключить
  Future<void> adminSetRequireLicence(bool on);
  // --- помощь
  /// Опубликованные статьи (в приложениях — без статей «только для сайта»)
  Future<List<HelpArticle>> helpArticles();
  /// «Статья была полезной?» — один голос с человека (можно изменить)
  Future<void> voteHelp(String articleId, bool helpful, {String? comment});
  Future<List<HelpArticle>> adminHelpArticles();
  Future<HelpArticle> adminSaveHelpArticle(HelpArticle a, {bool isNew = false});
  Future<void> adminDeleteHelpArticle(String id);
  Future<List<HelpRating>> adminHelpRatings();

  // --- команда и статистика (владелец)
  Future<List<TeamMember>> adminTeam();
  /// level: 'moderator' | 'owner' | null — убрать из команды
  Future<void> adminSetTeam(String email, String? level);
  /// period: 'day' | 'week' | 'month'
  Future<Dashboard> ownerDashboard(String period);
  /// Обезличенный счётчик посещений (без имён) + платформа и версия приложения
  Future<void> logVisit();
  /// Ошибка приложения — только текст ошибки (цифры и почта вырезаются на сервере)
  Future<void> logError(String message);
  /// Отчёт по рекламе за days дней: баннеры и кампании продвижения (владелец)
  Future<List<AdReportItem>> ownerAdReport(int days);
  /// Раздел разработчика: активные, возвраты, воронки, платформы, ошибки (владелец)
  Future<DevStats> devStats(int days);

  /// Удалить из хранилища фото документов по решённым и старым (30 дней) заявкам. Возвращает число файлов.
  Future<int> adminPurgeDocs();

  // --- чаты
  Future<String> startConversation(String propertyId);
  Future<List<Conversation>> conversations();
  Stream<List<ChatMessage>> messages(String conversationId);
  Future<void> sendMessage(String conversationId, String body);

  /// Непрочитанные: сколько переписок с новыми сообщениями (значок «Chats», считается до 11) и «прочитал переписку»
  Future<int> unreadCount();
  Future<void> markChatRead(String conversationId);

  /// Сигнал «пришло новое сообщение» (Realtime) — чтобы обновить значок без перезагрузки
  Stream<void> incomingMessages();
}

/// Фото, выбранные в демо-режиме, живут только в памяти (ключ 'mem:...').
class MemoryImages {
  static final Map<String, Uint8List> _store = {};
  static String put(String key, Uint8List bytes) {
    _store[key] = bytes;
    return 'mem:$key';
  }

  static Uint8List? get(String url) => _store[url.substring(4)];
}
