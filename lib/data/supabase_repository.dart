import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:supabase_flutter/supabase_flutter.dart' hide SortBy;

import '../config.dart';
import '../features.dart';
import '../models/models.dart';
import 'device_id.dart';
import 'images.dart';
import 'repository.dart';

/// Работа с настоящим сервером Supabase (таблицы из supabase/*.sql).
class SupabaseRepository implements Repository {
  SupabaseRepository() {
    // Сохранённый вход (после перезагрузки страницы) Supabase восстанавливает ещё до создания
    // репозитория, и это событие могло пройти мимо — поэтому сразу проверяем текущую сессию сами.
    final restored = _db.auth.currentUser;
    if (restored != null) {
      _loadProfile(restored).then((u) {
        if (_db.auth.currentUser?.id != u.id) return; // за это время успел выйти
        _user = u;
        _userCtrl.add(_user);
      });
    }
    _authSub = _db.auth.onAuthStateChange.listen((state) async {
      final u = state.session?.user;
      if (u != null && _user?.id == u.id && state.event == AuthChangeEvent.tokenRefreshed) {
        return; // токен обновился — профиль тот же, перечитывать не нужно
      }
      _user = u == null ? null : await _loadProfile(u);
      _userCtrl.add(_user);
    });
  }

  SupabaseClient get _db => Supabase.instance.client;
  final _userCtrl = StreamController<AppUser?>.broadcast();
  AppUser? _user;
  // ignore: unused_field
  StreamSubscription<AuthState>? _authSub;
  List<Area>? _areasCache;

  static const _bucket = 'property-images';

  @override
  bool get isDemo => false;

  // ---------------- авторизация ----------------
  @override
  AppUser? get currentUser => _user;

  @override
  Stream<AppUser?> get userChanges => _userCtrl.stream;

  Future<AppUser> _loadProfile(User u) async {
    try {
      // телефон в таблице профилей скрыт от всех — свой номер берём из Auth
      final row = await _db
          .from('profiles')
          .select('id, role, full_name, agency_name, phone_verified_at, id_verified_at, '
              'agent_licence_no, licence_verified_at, avatar_url, bio, created_at, contact_mode, team_level')
          .eq('id', u.id)
          .maybeSingle();
      Map<String, dynamic>? ver;
      try {
        ver = Map<String, dynamic>.from(await _db.rpc('my_verification') as Map);
      } catch (_) {/* не критично */}
      String? agencyId;
      try {
        final a = await _db.from('profiles').select('agency_id').eq('id', u.id).maybeSingle();
        agencyId = a?['agency_id'] as String?;
      } catch (_) {/* база ещё без 034 */}
      bool alerts = true;
      try {
        alerts = (await _db.rpc('my_email_alerts') as bool?) ?? true;
      } catch (_) {/* база ещё без 031 */}
      bool seeker = false;
      try {
        final s = await _db.from('profiles').select('is_seeker').eq('id', u.id).maybeSingle();
        seeker = (s?['is_seeker'] as bool?) ?? false;
      } catch (_) {/* база ещё без 040 */}
      return AppUser(
        id: u.id,
        email: u.email,
        fullName: row?['full_name'] as String? ?? u.userMetadata?['full_name'] as String?,
        phone: (ver?['phone'] as String?) ??
            ((u.phone?.isNotEmpty ?? false) ? '+${u.phone!.replaceAll('+', '')}' : u.userMetadata?['phone'] as String?),
        role: (row?['role'] as String?) ?? 'owner',
        teamLevel: row?['team_level'] as String?,
        agencyName: row?['agency_name'] as String?,
        phoneVerified: row?['phone_verified_at'] != null,
        idVerified: row?['id_verified_at'] != null,
        licenceNo: row?['agent_licence_no'] as String?,
        licenceVerified: row?['licence_verified_at'] != null,
        avatarUrl: row?['avatar_url'] as String?,
        bio: row?['bio'] as String?,
        whatsapp: ver?['whatsapp'] as String?,
        createdAt: DateTime.tryParse((row?['created_at'] as String?) ?? ''),
        idStatus: ver?['id_status'] as String?,
        idNote: ver?['id_note'] as String?,
        licenceNote: ver?['licence_note'] as String?,
        contactMode: (row?['contact_mode'] as String?) ?? 'phone',
        phoneChannel: ver?['phone_channel'] as String?,
        emailVerified: (ver?['email_verified'] as bool?) ?? false,
        marketingEmail: (ver?['marketing_email'] as bool?) ?? false,
        marketingWhatsapp: (ver?['marketing_whatsapp'] as bool?) ?? false,
        needsOnboarding: (ver?['needs_onboarding'] as bool?) ?? false,
        emailAlerts: alerts,
        agencyId: agencyId,
        isSeeker: seeker,
      );
    } catch (_) {
      return AppUser(id: u.id, email: u.email);
    }
  }

  Future<T> _guard<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on AuthException catch (e) {
      final m = e.message.toLowerCase();
      if (m.contains('email not confirmed') || e.code == 'email_not_confirmed') {
        throw AppException('Please confirm your email first — open the link we sent you.', code: 'CONFIRM_EMAIL');
      }
      if (m.contains('rate limit') || e.statusCode == '429') {
        throw AppException('Too many emails were sent. Please wait a few minutes and try again.', code: 'RATE_LIMIT');
      }
      throw AppException(e.message);
    } on PostgrestException catch (e) {
      if (e.message.contains('LISTING_LIMIT_REACHED')) {
        throw AppException('Listing limit reached', code: 'LISTING_LIMIT_REACHED');
      }
      if (e.message.contains('OWN_LISTING')) throw AppException('This is your own listing');
      if (e.message.contains('ACCOUNT_BLOCKED')) {
        throw AppException('Your account is blocked. Please contact Zumi support.', code: 'BLOCKED');
      }
      if (e.message.contains('NOT_ADMIN')) throw AppException('Only the Zumi team can do this');
      if (e.message.contains('PHONE_NOT_VERIFIED')) {
        throw AppException('Confirm your phone to see numbers', code: 'PHONE_NOT_VERIFIED');
      }
      if (e.message.contains('CHAT_ONLY')) {
        throw AppException('This author prefers chat — send a message instead', code: 'CHAT_ONLY');
      }
      if (e.message.contains('PHONE_FOR_MORE')) {
        throw AppException('You have seen 3 numbers today. Confirm your phone to see up to 15 a day.',
            code: 'PHONE_FOR_MORE');
      }
      if (e.message.contains('REVEAL_LIMIT')) {
        throw AppException('You have seen 15 numbers today. Please use chat or try again tomorrow.', code: 'LIMIT');
      }
      if (e.message.contains('NO_PHONE')) throw AppException('No phone number here — use chat');
      if (e.message.contains('PHONE_REQUIRED')) {
        throw AppException('Confirm your phone number to publish a listing.', code: 'PHONE_REQUIRED');
      }
      if (e.message.contains('ROOMS_OFF')) {
        throw AppException('Rooms & budget opens soon.', code: 'ROOMS_OFF');
      }
      if (e.message.contains('BILLING_OFF')) {
        throw AppException('Paid features are not available yet.', code: 'BILLING_OFF');
      }
      if (e.message.contains('USE_BOOST')) {
        throw AppException('Use "Boost" on your listing to promote it.', code: 'USE_BOOST');
      }
      if (e.message.contains('NO_CREDITS')) throw AppException('You have no boosts left', code: 'NO_CREDITS');
      if (e.message.contains('TOO_MANY_ORDERS')) {
        throw AppException('You have 5 unpaid orders. Pay or cancel one first.', code: 'TOO_MANY_ORDERS');
      }
      if (e.message.contains('BAD_ITEM')) throw AppException('This option is not available now', code: 'BAD_ITEM');
      if (e.message.contains('NOT_YOUR_LISTING')) {
        throw AppException('You can boost only your own active listing', code: 'NOT_YOUR_LISTING');
      }
      if (e.message.contains('AGENTS_ONLY')) throw AppException('This is for agents', code: 'AGENTS_ONLY');
      if (e.message.contains('OWNERS_ONLY')) throw AppException('This plan is for property owners', code: 'OWNERS_ONLY');
      for (final (k, msg) in const [
        ('ALREADY_IN_AGENCY', 'You are already in an agency. Leave it first.'),
        ('NOT_AGENCY_OWNER', 'Only the agency owner can do this.'),
        ('BAD_CODE', 'This invite link is not valid or was already used. Ask for a new one.'),
        ('OWNER_CANNOT_LEAVE', 'The agency owner cannot leave the agency.'),
        ('NOT_A_MEMBER', 'This agent is not in your agency.'),
        ('ASK_AGENCY_OWNER', 'Your agency owner buys plans and extra listings for the whole agency.'),
        ('TOO_MANY_INVITES', 'Too many invites today. Try again tomorrow.'),
        ('USE_INVITE', 'Join an agency with an invite link from its owner.'),
        ('UNDER_REVIEW', 'The Zumi team is checking this listing. Contacts are hidden for now.'),
        ('SLUG_TAKEN', 'This address is already taken — try another one.'),
        ('SLUG_RESERVED', 'This address is used by Zumi — try another one.'),
        ('BAD_SLUG', 'Use 3–40 small letters, numbers or dashes, for example john-banda.'),
        ('ASK_SUPPORT', 'Please write to support to change your account type.'),
        ('USER_NOT_FOUND', 'No account with this email.'),
        ('IN_AGENCY', 'This agent is in an agency — they must leave it first.'),
        ('NOT_AN_AGENT', 'The team prepares listings only for agent accounts.'),
        ('ACCOUNT_BLOCKED', 'This account is blocked.'),
        ('NOT_PREPARED', 'This listing is already published or was removed.'),
        ('PHONE_MISMATCH', 'This invite is for another phone number. Confirm the number from the invite.'),
        ('PHONE_VIA_WHATSAPP', 'To take a profile, confirm the phone from the invite with WhatsApp.'),
        ('TOO_MANY_CODES', 'Too many codes in an hour. Please wait a little and try again.'),
        ('INVITE_EXPIRED', 'This invite link has expired. Ask the Zumi team for a new one.'),
        ('INVITE_NOT_FOUND', 'This invite link is not valid or was already used.'),
        ('PHONE_HAS_ACCOUNT', 'This phone already has a Zumi account — prepare listings in that account instead.'),
        ('INVITE_EXISTS', 'There is already an open invite for this phone.'),
        ('BAD_PHONE', 'Please enter a valid phone number with the country code.'),
        ('NAME_REQUIRED', 'Please enter the agent\'s name.'),
        ('TOO_MANY_ROWS', 'Up to 200 rows at a time.'),
      ]) {
        if (e.message.contains(k)) throw AppException(msg, code: k);
      }
      if (e.message.contains('FINISH_SIGNUP')) {
        throw AppException('Please finish setting up your account first.', code: 'FINISH_SIGNUP');
      }
      if (e.message.contains('TERMS_REQUIRED')) {
        throw AppException('Please accept the Terms of Service and Privacy Policy', code: 'TERMS_REQUIRED');
      }
      if (e.message.contains('ALREADY_DONE')) throw AppException('Your account is already set up', code: 'ALREADY_DONE');
      if (e.message.contains('FEATURE_OFF')) throw AppException('This feature is not available');
      if (e.message.contains('PROMOTION_OFF')) {
        throw AppException('Promotion is turned off for now. The Zumi owner can turn it on in the team panel → Ads.',
            code: 'PROMOTION_OFF');
      }
      if (e.message.contains('TEAM_ACCOUNT')) {
        throw AppException('Team accounts do not post listings — use your personal Zumi account.', code: 'TEAM');
      }
      if (e.message.contains('OWNER_ONLY')) throw AppException('Only the Zumi owner can do this', code: 'OWNER_ONLY');
      if (e.message.contains('USER_NOT_FOUND')) throw AppException('No Zumi account with this email');
      if (e.message.contains('NOT_YOURSELF')) throw AppException('You cannot change your own role');
      if (e.message.contains('PHONE_TAKEN')) {
        throw AppException('This number is already confirmed on another Zumi account. '
            'One number can belong to one account — sign in to that account or contact support.', code: 'PHONE_TAKEN');
      }
      if (e.message.contains('BAD_PHONE')) throw AppException('Please enter the full phone number, e.g. +260 97 123 4567');
      if (e.message.contains('TOO_MANY_REQUESTS')) throw AppException('Too many requests. Please try again later.');
      if (e.message.contains('TOO_MANY_CODES')) throw AppException('Too many codes. Please wait an hour and try again.');
      if (e.message.contains('TOO_MANY_ATTEMPTS')) throw AppException('Too many wrong codes. Request a new code.');
      if (e.message.contains('CODE_EXPIRED')) throw AppException('The code has expired. Request a new one.');
      if (e.message.contains('CAMPAIGN_LIMIT')) {
        throw AppException('You can run up to 3 campaigns at the same time. Stop one to start a new one.');
      }
      if (e.message.contains('AGENTS_ONLY')) throw AppException('Promotion campaigns are for agents');
      if (e.message.contains('LICENCE_NOT_VERIFIED')) {
        throw AppException('Promotion is available after the Zumi team checks your ZIEA licence.', code: 'LICENCE');
      }
      if (e.message.contains('LICENCE_REQUIRED')) {
        throw AppException('Agents can publish listings after the Zumi team checks their ZIEA licence. '
            'Add your licence number in Profile → Get verified.', code: 'LICENCE');
      }
      if (e.message.contains('NOT_YOUR_LISTING')) throw AppException('Choose one of your active listings');
      if (e.message.contains('START_IN_PAST')) throw AppException('The start date cannot be in the past');
      if (e.message.contains('CAMPAIGN_STOPPED')) throw AppException('A stopped campaign cannot be started again');
      if (e.message.contains('NO_OWNER')) {
        throw AppException('This is a demo listing — chat is not available', code: 'NO_OWNER');
      }
      throw AppException(e.message, code: e.code);
    } on StorageException catch (e) {
      throw AppException('Photo upload failed: ${e.message}');
    }
  }

  @override
  Future<void> signIn({required String email, required String password}) => _guard(() async {
        final res = await _db.auth.signInWithPassword(email: email, password: password);
        if (res.user != null) {
          _user = await _loadProfile(res.user!);
          _userCtrl.add(_user);
        }
      });

  @override
  Future<void> signUp({
    required String email,
    required String password,
    required String fullName,
    required String phone,
    required String role,
    bool termsAccepted = true,
    String? licenceNo,
    bool marketing = false,
    String? agencyName,
    String? firmLicenceNo,
  }) =>
      _guard(() async {
        final res = await _db.auth.signUp(
          email: email,
          password: password,
          // на сайте ссылка из письма ведёт обратно на сайт — на страницу «Email confirmed» (051)
          emailRedirectTo: kIsWeb
              ? '${Uri.base.replace(query: '', fragment: '').toString().replaceAll(RegExp(r'[?#]+$'), '')}?email_confirmed=1'
              : null,
          data: {
            'full_name': fullName,
            'phone': phone,
            'role': role,
            'terms_accepted': termsAccepted,
            // отдельное согласие на хранение данных вне Замбии (галочка обязательна на экране регистрации)
            'data_abroad_consent': true,
            'data_abroad_consent_at': DateTime.now().toUtc().toIso8601String(),
            'marketing': marketing,
            if ((role == 'agent' || role == 'agency') && (licenceNo ?? '').trim().isNotEmpty) 'licence_no': licenceNo!.trim(),
            if (role == 'agency') 'agency_name': (agencyName ?? '').trim(),
            if (role == 'agency' && (firmLicenceNo ?? '').trim().isNotEmpty) 'firm_licence_no': firmLicenceNo!.trim(),
          },
        );
        // почта уже зарегистрирована: Supabase письмо НЕ отправляет и возвращает «пустого» пользователя
        if (res.session == null && (res.user?.identities?.isEmpty ?? false)) {
          throw AppException('This email already has a Zumi account. Sign in, or tap "Forgot password?".',
              code: 'EMAIL_EXISTS');
        }
        if (res.session == null) {
          throw AppException('Check your email to confirm the account, then sign in.', code: 'CONFIRM_EMAIL');
        }
        _user = await _loadProfile(res.user!);
        _userCtrl.add(_user);
      });

  @override
  Future<void> resendConfirmation(String email) => _guard(() async {
        await _db.auth.resend(
          type: OtpType.signup,
          email: email.trim(),
          emailRedirectTo: kIsWeb ? Uri.base.replace(query: '', fragment: '').toString().replaceAll(RegExp(r'[?#]+$'), '') : null,
        );
      });

  @override
  Future<void> signOut() => _db.auth.signOut();

  /// Адрес этой страницы без ?code=… — сюда Google и письма возвращают человека
  static String? get _returnUrl =>
      kIsWeb ? Uri.base.replace(query: '', fragment: '').toString().replaceAll(RegExp(r'[?#]+$'), '') : null;

  @override
  Future<void> signInWithGoogle() => _guard(() async {
        // на сайте страница уходит на Google; после входа Supabase сам подхватит сессию из ссылки
        await _db.auth.signInWithOAuth(OAuthProvider.google, redirectTo: _returnUrl);
      });

  @override
  Future<void> signInWithFacebook() => _guard(() async {
        await _db.auth.signInWithOAuth(OAuthProvider.facebook, redirectTo: _returnUrl, scopes: 'email');
      });

  @override
  Future<void> completeSignup({
    required String role,
    required String fullName,
    required String phone,
    String? licenceNo,
    required bool termsAccepted,
    bool marketing = false,
  }) =>
      _guard(() async {
        _requireUserId();
        await _db.rpc('complete_signup', params: {
          'p_role': role,
          'p_full_name': fullName.trim(),
          'p_phone': phone.trim(),
          'p_licence': role == 'agent' ? licenceNo?.trim() : null,
          'p_terms': termsAccepted,
          'p_marketing': marketing,
        });
        // отдельное согласие на хранение данных вне Замбии — сохраняем в аккаунте (галочка обязательна)
        try {
          await _db.auth.updateUser(UserAttributes(data: {
            'data_abroad_consent': true,
            'data_abroad_consent_at': DateTime.now().toUtc().toIso8601String(),
          }));
        } catch (_) {/* не мешаем регистрации */}
        await _reloadUser();
      });

  @override
  Future<void> setMarketing(String channel, bool on) => _guard(() async {
        _requireUserId();
        await _db.rpc('set_marketing', params: {'p_channel': channel, 'p_on': on});
        await _reloadUser();
      });

  @override
  Future<void> refreshUser() => _reloadUser();

  @override
  Future<void> sendPasswordReset(String email) => _guard(() async {
        // письмо «Reset Password» должно содержать код {{ .Token }} (см. README)
        await _db.auth.resetPasswordForEmail(email.trim());
      });

  @override
  Future<void> resetPasswordWithCode({required String email, required String code, required String newPassword}) =>
      _guard(() async {
        await _db.auth.verifyOTP(type: OtpType.recovery, email: email.trim(), token: code.trim());
        await _db.auth.updateUser(UserAttributes(password: newPassword));
        await _reloadUser();
      });

  @override
  Future<void> changePassword(String newPassword) => _guard(() async {
        _requireUserId();
        await _db.auth.updateUser(UserAttributes(password: newPassword));
      });

  @override
  Future<void> deleteAccount() => _guard(() async {
        final uid = _requireUserId();
        // файлы удаляем через Storage API (из SQL их удалить нельзя)
        for (final bucket in const [_bucket, 'avatars', 'verification-docs', 'campaign-images']) {
          try {
            await _removeFolder(bucket, uid);
          } catch (_) {/* не критично */}
        }
        await _db.rpc('delete_my_account');
        await _db.auth.signOut();
        _user = null;
        _userCtrl.add(null);
      });

  Future<void> _removeFolder(String bucket, String prefix) async {
    final store = _db.storage.from(bucket);
    final items = await store.list(path: prefix);
    final files = <String>[];
    for (final it in items) {
      final path = '$prefix/${it.name}';
      if (it.id == null) {
        await _removeFolder(bucket, path); // это папка
      } else {
        files.add(path);
      }
    }
    if (files.isNotEmpty) await store.remove(files);
  }

  /// Путь файла внутри bucket по его публичной ссылке
  String? _pathIn(String url, String bucket) {
    final marker = '/object/public/$bucket/';
    final i = url.indexOf(marker);
    return i < 0 ? null : Uri.decodeComponent(url.substring(i + marker.length).split('?').first);
  }

  String _requireUserId() {
    final id = _db.auth.currentUser?.id;
    if (id == null) throw AppException('Please sign in first', code: 'AUTH');
    return id;
  }

  // ---------------- поиск ----------------
  @override
  Future<List<Area>> areas() => _guard(() async {
        if (_areasCache != null) return _areasCache!;
        // центр района отдаём как lat/lng через area_stats
        final rows = await _db.from('area_stats').select('id, city, name, lat, lng');
        List<Map<String, dynamic>> extra;
        try {
          extra = await _db.from('areas').select('id, tagline, image_url, kind');
        } on PostgrestException {
          // база ещё без 030 (нет колонки kind) — работаем по-старому
          extra = await _db.from('areas').select('id, tagline, image_url');
        }
        final byId = {for (final r in extra) r['id']: r};
        _areasCache = rows.map((r) {
          final e = byId[r['id']];
          return Area.fromMap({...r, 'tagline': e?['tagline'], 'image_url': e?['image_url'], 'kind': e?['kind']});
        }).toList()
          ..sort((a, b) => a.name.compareTo(b.name));
        return _areasCache!;
      });

  /// Один и тот же дом у нескольких агентов (группа повторов, миграция 042) — в поиске одна карточка.
  /// Остальные видны на странице объявления в блоке «Also offered by». До 042 поля нет — ничего не меняется.
  static Iterable<Map<String, dynamic>> _leads(List<Map<String, dynamic>> rows) => rows.where((r) => r['dup_lead'] != false);

  /// Общие фильтры поиска. Объявления, не подтверждённые 37 дней, не показываются.
  PostgrestFilterBuilder<PostgrestList> _filtered(SearchFilters f, {String columns = '*', bool withPrice = true}) {
    var q = _db.from('property_feed').select(columns).eq('status', 'active').eq('is_fresh', true);
    if (f.dealType != null) q = q.eq('deal_type', f.dealType == DealType.sale ? 'sale' : 'rent');
    if (f.rentPeriod != null && f.dealType != DealType.sale) q = q.eq('rent_period', f.rentPeriod!);
    // комнаты живут в своём разделе «Rooms & budget» — в обычном поиске их нет
    q = f.propertyType != null ? q.eq('property_type', f.propertyType!.name) : q.neq('property_type', 'room');
    if (f.city.isNotEmpty) q = q.eq('city', f.city);
    if (f.areaId != null) q = q.eq('area_id', f.areaId!);
    final text = f.query.trim().replaceAll(RegExp(r'[,()%*\\]'), ' ');
    if (text.isNotEmpty) {
      q = q.or('title.ilike.%$text%,area_name.ilike.%$text%,address.ilike.%$text%');
    }
    if (withPrice && f.hasPrice) q = q.eq('currency', f.currency);
    if (withPrice && f.minPrice != null) q = q.gte('price', f.minPrice!);
    if (withPrice && f.maxPrice != null) q = q.lte('price', f.maxPrice!);
    if (f.minBedrooms != null) q = q.gte('bedrooms', f.minBedrooms!);
    if (f.minBathrooms != null) q = q.gte('bathrooms', f.minBathrooms!);
    if (f.kidsAllowed) q = q.eq('kids_allowed', true);
    if (f.petsAllowed) q = q.eq('pets_allowed', true);
    if (f.amenities.isNotEmpty) q = q.contains('amenities', f.amenities.toList());
    if (f.onlyOwner && !f.onlyAgent) q = q.eq('listed_by', 'owner');
    if (f.onlyAgent && !f.onlyOwner) q = q.eq('listed_by', 'agent');
    if (f.leaseTerm != null) q = q.eq('lease_term', f.leaseTerm!);
    if (f.maxAdvance != null) q = q.lte('advance_months', f.maxAdvance!);
    if (f.onlyVerified) q = q.eq('owner_identity_verified', true);
    if (f.onlyLocationVerified) q = q.eq('property_verified', true);
    if (f.minSqm != null) q = q.gte('area_sqm', f.minSqm!);
    if (f.maxSqm != null) q = q.lte('area_sqm', f.maxSqm!);
    return q;
  }

  @override
  Future<List<Property>> search(SearchFilters f, {int limit = 30, int offset = 0}) => _guard(() async {
        if (offset == 0) _logSearch(f);
        final ordered = _filtered(f).order('is_promoted', ascending: false);
        final PostgrestTransformBuilder<PostgrestList> sorted = switch (f.sort) {
          SortBy.newest => ordered.order('created_at', ascending: false),
          SortBy.priceAsc => ordered.order('price', ascending: true),
          SortBy.priceDesc => ordered.order('price', ascending: false),
        };
        final rows = await sorted.range(offset, offset + limit - 1);
        return _leads(rows).map(Property.fromMap).toList();
      });

  @override
  Future<int> countListings(SearchFilters f) => _guard(() async {
        final res = await _filtered(f, columns: 'id').count(CountOption.exact);
        return res.count;
      });

  @override
  Future<List<double>> priceSamples(SearchFilters f) => _guard(() async {
        final rows = await _filtered(f, columns: 'price', withPrice: false).eq('currency', f.currency).limit(2000);
        return rows.map((r) => ((r['price'] as num?) ?? 0).toDouble()).toList();
      });

  @override
  Future<Map<int, int>> areaCounts() => _guard(() async {
        final rows = await _db.from('area_stats').select('id, listings_count');
        return {for (final r in rows) (r['id'] as num).toInt(): ((r['listings_count'] as num?) ?? 0).toInt()};
      });

  @override
  Future<List<Property>> popular({String city = 'Lusaka', int limit = 8}) => _guard(() async {
        final rows = await _filtered(SearchFilters(city: city)).order('views_count', ascending: false).limit(limit);
        return _leads(rows).map(Property.fromMap).toList();
      });

  @override
  Future<Property?> getProperty(String id) => _guard(() async {
        final row = await _db.from('property_feed').select().eq('id', id).maybeSingle();
        return row == null ? null : Property.fromMap(row);
      });

  @override
  Future<List<Property>> byIds(List<String> ids) => _guard(() async {
        if (ids.isEmpty) return <Property>[];
        final rows = await _db.from('property_feed').select().inFilter('id', ids);
        final map = {for (final r in rows) r['id'] as String: Property.fromMap(r)};
        return ids.map((id) => map[id]).whereType<Property>().toList();
      });

  @override
  Future<void> incrementViews(String id) async {
    try {
      await _db.rpc('log_listing_view', params: {'pid': id, 'device': await DeviceId.get()});
    } catch (_) {/* не критично */}
  }

  @override
  Future<PriceStats> areaPriceStats({
    required int areaId,
    required DealType deal,
    required PropertyType type,
    int? bedrooms,
    String? rentPeriod,
    String currency = 'ZMW',
    String? excludeId,
  }) async {
    try {
      final res = await _db.rpc('area_price_stats', params: {
        'p_area': areaId,
        'p_deal': deal.name,
        'p_type': type.name,
        'p_beds': type == PropertyType.land ? null : bedrooms,
        'p_period': deal == DealType.rent ? rentPeriod : null,
        'p_currency': currency,
        'p_exclude': excludeId,
      });
      return PriceStats.fromMap(Map<String, dynamic>.from(res as Map));
    } catch (_) {
      return const PriceStats(0); // подсказка не должна мешать
    }
  }

  @override
  Future<Map<String, ListingStats>> myListingAdvice() async {
    if (_db.auth.currentUser == null) return const {};
    try {
      final res = await _db.rpc('my_listing_advice') as List? ?? const [];
      final list = res.map((r) => ListingStats.fromMap(Map<String, dynamic>.from(r as Map)));
      return {for (final s in list) s.id: s};
    } catch (_) {
      return const {};
    }
  }

  // ---------------- избранное ----------------
  @override
  Future<Set<String>> favoriteIds() async {
    if (_db.auth.currentUser == null) return {};
    return _guard(() async {
      final rows = await _db.from('favorites').select('property_id');
      return rows.map((r) => r['property_id'] as String).toSet();
    });
  }

  @override
  Future<void> setFavorite(String propertyId, bool value) async {
    final uid = _db.auth.currentUser?.id;
    if (uid == null) return; // без входа избранное хранится только на телефоне
    await _guard(() async {
      if (value) {
        await _db.from('favorites').upsert({'user_id': uid, 'property_id': propertyId});
      } else {
        await _db.from('favorites').delete().eq('user_id', uid).eq('property_id', propertyId);
      }
    });
  }

  // ---------------- мои объявления ----------------
  @override
  Future<Quota> myQuota() => _guard(() async {
        _requireUserId();
        final res = await _db.rpc('my_listing_quota');
        final row = (res as List).first as Map<String, dynamic>;
        return Quota((row['used'] as num).toInt(), (row['allowed'] as num).toInt());
      });

  @override
  Future<List<Property>> myListings() => _guard(() async {
        final uid = _requireUserId();
        final rows = await _db
            .from('property_feed')
            .select()
            .eq('owner_id', uid)
            .order('created_at', ascending: false);
        return rows.map(Property.fromMap).toList();
      });

  @override
  Future<Property> createListing(ListingDraft d) => _guard(() async {
        final uid = _requireUserId();
        final area = d.area;
        final lat = d.lat ?? area?.lat ?? -15.4167;
        final lng = d.lng ?? area?.lng ?? 28.2833;

        final inserted = await _db
            .from('properties')
            .insert({
              'owner_id': uid,
              'title': d.title.trim(),
              'description': d.description.trim(),
              'deal_type': d.dealType == DealType.sale ? 'sale' : 'rent',
              'property_type': d.propertyType.name,
              'price': d.price ?? 0,
              'currency': d.currency,
              'rent_period': d.dealType == DealType.rent ? d.rentPeriod : null,
              'bedrooms': d.propertyType == PropertyType.land ? null : d.bedrooms,
              'bathrooms': d.propertyType == PropertyType.land ? null : d.bathrooms,
              'area_sqm': d.areaSqm,
              'amenities': d.amenities.toList(),
              'area_id': area?.id,
              'location': 'SRID=4326;POINT($lng $lat)',
              'address': d.address.trim().isEmpty ? null : d.address.trim(),
              'nearby': d.nearby,
              'contact_phone': d.contactPhone.trim(),
              'contact_name': _user?.fullName,
              'status': 'active',
              'room_info': d.propertyType == PropertyType.room ? d.roomInfo.toJson() : null,
              'units_total': d.unitsTotalToSave,
              'units_available': d.unitsAvailableToSave,
              // поле из миграции 037: отправляем, только если указано (до миграции объявления сохраняются)
              if (d.advanceMonthsToSave != null || d.hadAdvance) 'advance_months': d.advanceMonthsToSave,
            })
            .select('id')
            .single();
        final id = inserted['id'] as String;

        // фото → Storage (оригинал + маленькая копия), ссылки → property_images
        final imageRows = await _photoRows(uid, id, d.photos, const {});
        if (imageRows.isNotEmpty) await _db.from('property_images').insert(imageRows);

        final p = await getProperty(id);
        if (p == null) throw AppException('Listing was saved but could not be loaded');
        return p;
      });

  // ---------- команда готовит объявления за агента (044) и «забрать профиль» (045) ----------
  /// Те же поля, что у формы агента, — для серверной функции _make_prepared
  Map<String, dynamic> _draftFields(ListingDraft d) {
    final area = d.area;
    return {
      'title': d.title.trim(),
      'description': d.description.trim(),
      'deal_type': d.dealType == DealType.sale ? 'sale' : 'rent',
      'property_type': d.propertyType.name,
      'price': d.price ?? 0,
      'currency': d.currency,
      'rent_period': d.dealType == DealType.rent ? d.rentPeriod : null,
      'bedrooms': d.propertyType == PropertyType.land ? null : d.bedrooms,
      'bathrooms': d.propertyType == PropertyType.land ? null : d.bathrooms,
      'area_sqm': d.areaSqm,
      'amenities': d.amenities.toList(),
      'area_id': area?.id,
      'lat': d.lat ?? area?.lat,
      'lng': d.lng ?? area?.lng,
      'address': d.address.trim(),
      'nearby': d.nearby,
      'contact_phone': d.contactPhone.trim(),
      'room_info': d.propertyType == PropertyType.room ? d.roomInfo.toJson() : null,
      'units_total': d.unitsTotalToSave,
      'units_available': d.unitsAvailableToSave,
      'advance_months': d.advanceMonthsToSave,
    };
  }

  @override
  Future<String> adminCreateDraft(DraftTarget t, ListingDraft d) => _guard(() async {
        final uid = _requireUserId();
        final fields = _draftFields(d);
        final id = t.agentId != null
            ? await _db.rpc('admin_create_draft', params: {'p_agent': t.agentId, 'p': fields}) as String
            : await _db.rpc('admin_create_invite_draft', params: {'p_invite': t.inviteId, 'p': fields}) as String;
        // фото: файлы — в папку сотрудника команды, ссылки — к черновику агента
        final rows = await _photoRows(uid, id, d.photos, const {});
        if (rows.isNotEmpty) {
          await _db.rpc('admin_set_draft_images', params: {
            'p_property': id,
            'p_rows': [for (final r in rows) {'url': r['url'], 'thumb_url': r['thumb_url']}],
          });
        }
        return id;
      });

  @override
  Future<List<ImportRowResult>> adminImportDrafts(DraftTarget t, List<Map<String, dynamic>> rows) => _guard(() async {
        final res = await _db.rpc('admin_import_drafts',
            params: {'p_agent': t.agentId, 'p_rows': rows, 'p_invite': t.inviteId}) as List;
        return res.map((e) => ImportRowResult.fromMap(Map<String, dynamic>.from(e as Map))).toList();
      });

  @override
  Future<int> adminSetDraftPhotos(String propertyId, List<PickedPhoto> photos) => _guard(() async {
        final uid = _requireUserId();
        final rows = await _photoRows(uid, propertyId, photos, const {});
        await _db.rpc('admin_set_draft_images', params: {
          'p_property': propertyId,
          'p_rows': [for (final r in rows) {'url': r['url'], 'thumb_url': r['thumb_url']}],
        });
        return rows.length;
      });

  @override
  Future<String> publishPrepared(String id) =>
      _guard(() async => (await _db.rpc('publish_prepared', params: {'p_property': id})) as String);

  @override
  Future<List<AgentInvite>> adminInvites() => _guard(() async {
        final res = await _db.rpc('admin_invites') as List? ?? const [];
        return res.map((e) => AgentInvite.fromMap(Map<String, dynamic>.from(e as Map))).toList();
      });

  @override
  Future<(String, String)> adminCreateInvite(String name, String? agency, String phone) => _guard(() async {
        final res = Map<String, dynamic>.from(await _db.rpc('admin_create_invite',
            params: {'p_name': name, 'p_agency': agency, 'p_phone': phone}) as Map);
        return (res['id'] as String, res['token'] as String);
      });

  @override
  Future<String> adminInviteNewLink(String id) => _guard(() async {
        final res = Map<String, dynamic>.from(await _db.rpc('admin_invite_new_link', params: {'p_invite': id}) as Map);
        return res['token'] as String;
      });

  @override
  Future<void> adminCancelInvite(String id) =>
      _guard(() async => _db.rpc('admin_cancel_invite', params: {'p_invite': id}));

  @override
  Future<Map<String, dynamic>> claimProfileInfo(String token) => _guard(() async =>
      Map<String, dynamic>.from((await _db.rpc('claim_profile_info', params: {'p_token': token})) as Map? ?? const {}));

  @override
  Future<int> claimProfile(String token) =>
      _guard(() async => ((await _db.rpc('claim_profile', params: {'p_token': token})) as num).toInt());

  /// Строки property_images по порядку фото. Новые фото загружаются, старые остаются как были.
  Future<List<Map<String, dynamic>>> _photoRows(
    String uid,
    String propertyId,
    List<PickedPhoto> photos,
    Map<String, String?> thumbOf,
  ) async {
    final store = _db.storage.from(_bucket);
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i < photos.length; i++) {
      final ph = photos[i];
      if (ph.isExisting) {
        final t = thumbOf[ph.url];
        rows.add({'property_id': propertyId, 'url': ph.url, 'thumb_url': t == ph.url ? null : t, 'sort_order': i});
        continue;
      }
      final base = '$uid/$propertyId/${DateTime.now().millisecondsSinceEpoch}_$i';
      await store.uploadBinary('$base.jpg', ph.bytes,
          fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: false));
      String? thumbUrl;
      final thumb = await makeThumb(ph.bytes);
      if (thumb != null) {
        await store.uploadBinary('${base}_t.jpg', thumb,
            fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: false));
        thumbUrl = store.getPublicUrl('${base}_t.jpg');
      }
      rows.add({'property_id': propertyId, 'url': store.getPublicUrl('$base.jpg'), 'thumb_url': thumbUrl, 'sort_order': i});
    }
    return rows;
  }

  @override
  Future<Property> updateListing(String id, ListingDraft d) => _guard(() async {
        final uid = _requireUserId();
        final old = await getProperty(id);
        if (old == null) throw AppException('Listing not found');
        final lat = d.lat ?? d.area?.lat ?? old.lat;
        final lng = d.lng ?? d.area?.lng ?? old.lng;
        final moved = (lat - old.lat).abs() > 1e-7 || (lng - old.lng).abs() > 1e-7;

        await _db.from('properties').update({
          'title': d.title.trim(),
          'description': d.description.trim(),
          'deal_type': d.dealType == DealType.sale ? 'sale' : 'rent',
          'property_type': d.propertyType.name,
          'price': d.price ?? old.price,
          'currency': d.currency,
          'rent_period': d.dealType == DealType.rent ? d.rentPeriod : null,
          'bedrooms': d.propertyType == PropertyType.land ? null : d.bedrooms,
          'bathrooms': d.propertyType == PropertyType.land ? null : d.bathrooms,
          'area_sqm': d.areaSqm,
          'amenities': d.amenities.toList(),
          if (d.area != null) 'area_id': d.area!.id,
          // точку меняем только если её сдвинули — иначе проверка места сохраняется
          if (moved) 'location': 'SRID=4326;POINT($lng $lat)',
          'address': d.address.trim().isEmpty ? null : d.address.trim(),
          'nearby': d.nearby,
          'contact_phone': d.contactPhone.trim(),
          'room_info': d.propertyType == PropertyType.room ? d.roomInfo.toJson() : null,
              'units_total': d.unitsTotalToSave,
              'units_available': d.unitsAvailableToSave,
              // поле из миграции 037: отправляем, только если указано (до миграции объявления сохраняются)
              if (d.advanceMonthsToSave != null || d.hadAdvance) 'advance_months': d.advanceMonthsToSave,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }).eq('id', id);

        // фото: собираем новый порядок, лишние файлы удаляем
        final thumbOf = <String, String?>{
          for (var i = 0; i < old.images.length; i++) old.images[i]: old.thumbAt(i),
        };
        final rows = await _photoRows(uid, id, d.photos, thumbOf);
        await _db.from('property_images').delete().eq('property_id', id);
        if (rows.isNotEmpty) await _db.from('property_images').insert(rows);

        final kept = {for (final ph in d.photos) if (ph.isExisting) ph.url!};
        final removed = <String>[];
        for (var i = 0; i < old.images.length; i++) {
          if (kept.contains(old.images[i])) continue;
          removed.add(old.images[i]);
          final t = old.thumbAt(i);
          if (t != null && t != old.images[i]) removed.add(t);
        }
        final paths = removed.map((u) => _pathIn(u, _bucket)).whereType<String>().toList();
        if (paths.isNotEmpty) {
          try {
            await _db.storage.from(_bucket).remove(paths);
          } catch (_) {/* не критично */}
        }
        await _db.rpc('touch_listing', params: {'pid': id});

        final p = await getProperty(id);
        if (p == null) throw AppException('Listing was saved but could not be loaded');
        return p;
      });

  @override
  Future<void> setListingStatus(String id, String status) => _guard(() async {
        await _db.from('properties').update({'status': status}).eq('id', id);
      });

  @override
  Future<void> deleteListing(String id) => _guard(() async {
        await _db.from('properties').delete().eq('id', id);
      });

  // ---------------- ZumiCheck ----------------
  @override
  Future<void> reportListing(String propertyId, String reason, String? details) => _guard(() async {
        final uid = _requireUserId();
        try {
          await _db.from('listing_reports').insert({
            'property_id': propertyId,
            'reporter_id': uid,
            'reason': reason,
            'details': details,
          });
        } on PostgrestException catch (e) {
          if (e.code == '23505') throw AppException('You have already reported this listing');
          rethrow;
        }
      });

  Future<void> _reloadUser() async {
    final u = _db.auth.currentUser;
    if (u == null) return;
    _user = await _loadProfile(u);
    _userCtrl.add(_user);
  }

  @override
  Future<void> updateProfile({
    String? fullName,
    String? agencyName,
    String? bio,
    String? whatsapp,
    String? contactMode,
  }) =>
      _guard(() async {
        final uid = _requireUserId();
        String? clean(String v) => v.trim().isEmpty ? null : v.trim();
        await _db.from('profiles').update({
          if (fullName != null) 'full_name': fullName.trim(),
          if (agencyName != null) 'agency_name': clean(agencyName),
          if (bio != null) 'bio': clean(bio),
          if (whatsapp != null) 'whatsapp': clean(whatsapp),
          if (contactMode != null) 'contact_mode': contactMode,
        }).eq('id', uid);
        await _reloadUser();
      });

  @override
  Future<void> uploadAvatar(PickedPhoto photo) => _guard(() async {
        final uid = _requireUserId();
        final bytes = await makeAvatar(photo.bytes) ?? photo.bytes;
        final path = '$uid/avatar_${DateTime.now().millisecondsSinceEpoch}.jpg';
        final store = _db.storage.from('avatars');
        await store.uploadBinary(path, bytes, fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: true));
        final oldUrl = _user?.avatarUrl;
        await _db.from('profiles').update({'avatar_url': store.getPublicUrl(path)}).eq('id', uid);
        final oldPath = oldUrl == null ? null : _pathIn(oldUrl, 'avatars');
        if (oldPath != null) {
          try {
            await store.remove([oldPath]);
          } catch (_) {/* не критично */}
        }
        await _reloadUser();
      });

  @override
  Future<PublicProfile?> publicProfile(String userId) => _guard(() async {
        if (userId.startsWith('demo:')) return _demoAuthor(userId);
        final res = await _db.rpc('public_profile', params: {'uid': userId}) as List;
        if (res.isEmpty) return null;
        final p = PublicProfile.fromMap(Map<String, dynamic>.from(res.first as Map));
        try {
          final a = await _db.from('profiles').select('agency_id').eq('id', userId).maybeSingle();
          return p.withAgency(a?['agency_id'] as String?);
        } catch (_) {
          return p; // база ещё без 034
        }
      });

  /// Демо-объявления без автора: «каталог» собираем по имени в объявлении
  Future<PublicProfile?> _demoAuthor(String userId) async {
    final name = userId.substring(5);
    final rows = await _db
        .from('property_feed')
        .select('listed_by, created_at')
        .eq('is_demo', true)
        .eq('contact_name', name)
        .eq('status', 'active');
    if (rows.isEmpty) return null;
    final agent = rows.any((r) => r['listed_by'] == 'agent');
    return PublicProfile(
      id: userId,
      role: agent ? 'agent' : 'owner',
      fullName: name,
      agencyName: agent ? name : null,
      phoneVerified: true,
      memberSince: rows.map((r) => DateTime.parse(r['created_at'] as String)).reduce((a, b) => a.isBefore(b) ? a : b),
      activeListings: rows.length,
    );
  }

  @override
  Future<List<Property>> listingsBy(String userId) => _guard(() async {
        if (userId.startsWith('demo:')) {
          final rows = await _db
              .from('property_feed')
              .select()
              .eq('is_demo', true)
              .eq('contact_name', userId.substring(5))
              .eq('status', 'active')
              .order('created_at', ascending: false)
              .limit(60);
          return rows.map(Property.fromMap).toList();
        }
        final rows = await _db
            .from('property_feed')
            .select()
            .eq('owner_id', userId)
            .eq('status', 'active')
            .eq('is_fresh', true)
            .order('created_at', ascending: false)
            .limit(60);
        return rows.map(Property.fromMap).toList();
      });

  @override
  Future<void> submitAgentLicence(String licenceNo) => _guard(() async {
        final uid = _requireUserId();
        await _db.from('profiles').update({'agent_licence_no': licenceNo.trim()}).eq('id', uid);
        await _reloadUser();
      });

  @override
  Future<bool> sendCode(String channel, String destination) => _guard(() async {
        _requireUserId();
        // код создаёт сервер; в тестовом режиме он всегда 123456
        final res = await _db.rpc('request_verification_code', params: {'p_channel': channel, 'p_destination': destination});
        return (Map<String, dynamic>.from(res as Map)['test_mode'] as bool?) ?? false;
      });

  @override
  Future<void> verifyCode(String channel, String destination, String code) => _guard(() async {
        final res = await _db.rpc('verify_verification_code',
            params: {'p_channel': channel, 'p_destination': destination, 'p_code': code});
        if (res == 'taken') {
          throw AppException('This number is already confirmed on another Zumi account.', code: 'PHONE_TAKEN');
        }
        if (res != 'ok') throw AppException('Wrong code. Please check and try again.');
        await _reloadUser();
      });

  @override
  Future<String> revealPhone(String propertyId) => _guard(() async {
        _requireUserId();
        final res = await _db.rpc('reveal_phone', params: {'pid': propertyId});
        trackInterest('contact', propertyId: propertyId);
        return (res as String?) ?? '';
      });

  @override
  Future<String> revealAgentWhatsapp(String agentId) => _guard(() async {
        _requireUserId();
        final res = await _db.rpc('reveal_agent_whatsapp', params: {'agent': agentId});
        return (res as String?) ?? '';
      });

  @override
  Future<String?> myListingPhone(String propertyId) async {
    try {
      return await _db.rpc('my_listing_phone', params: {'pid': propertyId}) as String?;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> answerStillAvailable(String propertyId, bool available) => _guard(() async {
        await _db.rpc('answer_still_available', params: {'pid': propertyId, 'p_available': available});
      });

  // ---------------- платные функции ----------------
  @override
  Future<List<PriceItem>> priceList({bool all = false}) => _guard(() async {
        var q = _db.from('price_list').select();
        if (!all) q = q.eq('active', true);
        final rows = await q.order('sort');
        return rows.map(PriceItem.fromMap).toList();
      });

  @override
  Future<BillingInfo> myBilling() => _guard(() async {
        _requireUserId();
        final r = await _db.rpc('my_billing');
        return r == null ? const BillingInfo() : BillingInfo.fromMap(Map<String, dynamic>.from(r as Map));
      });

  @override
  Future<OrderInfo> createOrder(String itemCode, {String? propertyId, String? phone}) => _guard(() async {
        _requireUserId();
        final r = Map<String, dynamic>.from(await _db.rpc('create_order', params: {
          'p_item': itemCode,
          'p_property': propertyId,
          'p_phone': (phone ?? '').trim().isEmpty ? null : phone!.trim(),
        }) as Map);
        return OrderInfo.fromMap({...r, 'item_code': itemCode});
      });

  @override
  Future<List<OrderInfo>> myOrders() => _guard(() async {
        final uid = _requireUserId();
        final rows = await _db
            .from('orders')
            .select('*, price_list(title)')
            .eq('user_id', uid)
            .order('created_at', ascending: false)
            .limit(50);
        return rows.map(OrderInfo.fromMap).toList();
      });

  @override
  Future<void> cancelOrder(String orderId) => _guard(() async {
        await _db.rpc('cancel_order', params: {'p_order': orderId});
      });

  @override
  Future<void> useBoostCredit(String propertyId) => _guard(() async {
        await _db.rpc('use_boost_credit', params: {'p_property': propertyId});
      });

  @override
  Future<BillingStatus> billingStatus() => _guard(() async {
        return BillingStatus.fromMap(Map<String, dynamic>.from(await _db.rpc('admin_billing_status') as Map));
      });

  @override
  Future<void> setBillingEnabled(bool on) => _guard(() async {
        await _db.rpc('admin_set_setting', params: {'p_key': 'billing_enabled', 'p_value': on ? 'true' : 'false'});
      });

  @override
  Future<void> setPaymentInfo(String text) => _guard(() async {
        await _db.rpc('admin_set_setting', params: {'p_key': 'manual_payment_info', 'p_value': text.trim()});
      });

  @override
  Future<void> setPrice(String code, double amount, bool active) => _guard(() async {
        await _db.rpc('admin_set_price', params: {'p_code': code, 'p_amount': amount, 'p_active': active});
      });

  @override
  Future<List<OrderInfo>> adminOrders({String? status}) => _guard(() async {
        final rows = await _db.rpc('admin_orders', params: {'p_status': status, 'p_limit': 200}) as List;
        return rows.map((r) => OrderInfo.fromMap(Map<String, dynamic>.from(r as Map))).toList();
      });

  @override
  Future<void> adminMarkOrder(String orderId, String status, {String? note}) => _guard(() async {
        await _db.rpc('admin_mark_order', params: {'p_order': orderId, 'p_status': status, 'p_note': note});
      });

  @override
  Future<String> phoneCodeStatus(String code) async =>
      (await _db.rpc('phone_code_status', params: {'p_code': code}))?.toString() ?? 'waiting';

  @override
  Future<({String code, String secret, String? waNumber, String? smsNumber})> startPhoneLogin(String via,
          {String purpose = 'login'}) =>
      _guard(() async {
        final r = Map<String, dynamic>.from(await _db.rpc('start_phone_login',
            params: {'p_via': via, if (purpose != 'login') 'p_purpose': purpose}) as Map);
        return (
          code: r['code'] as String,
          secret: r['secret'] as String,
          waNumber: r['number'] as String?,
          smsNumber: r['sms_number'] as String?,
        );
      });

  @override
  Future<int> claimSignup({required String token, required String code, required String secret,
          required String email, required String fullName}) =>
      _guard(() async {
        Map<String, dynamic> data = const {};
        try {
          final res = await _db.functions.invoke('claim-signup',
              body: {'token': token, 'code': code, 'secret': secret, 'email': email, 'full_name': fullName});
          if (res.data is Map) data = Map<String, dynamic>.from(res.data as Map);
        } on FunctionException catch (e) {
          if (e.details is Map) data = Map<String, dynamic>.from(e.details as Map);
        }
        final err = data['error'] as String?;
        if (err != null) {
          throw AppException(
              switch (err) {
                'email_exists' => 'This email already has a Zumi account. Sign in with it below, '
                    'then open your invite link again.',
                'bad_email' => 'Please enter a valid email address.',
                'PHONE_MISMATCH' => 'The message came from a different number than the one in your invite. '
                    'Send it from the invite number.',
                'PHONE_TAKEN' => 'This number is already confirmed on another Zumi account.',
                'CODE_EXPIRED' => 'The code expired. Tap the button again.',
                'INVITE_EXPIRED' => 'This invite has expired. Ask the Zumi team for a new link.',
                'INVITE_NOT_FOUND' => 'This invite link is not valid or was already used.',
                _ => 'Something went wrong. Please try again.',
              },
              code: err);
        }
        final hash = data['token_hash'] as String?;
        if (hash != null) await _db.auth.verifyOTP(type: OtpType.magiclink, tokenHash: hash);
        return (data['drafts'] as num?)?.toInt() ?? 0;
      });

  @override
  Future<bool> phoneSignup({required String code, required String secret, required String email,
          required String fullName, required String role, String? agencyName, bool marketing = false}) =>
      _guard(() async {
        Map<String, dynamic> data = const {};
        try {
          final res = await _db.functions.invoke('claim-signup', body: {
            'mode': 'signup', 'code': code, 'secret': secret, 'email': email, 'full_name': fullName,
            'role': role, 'agency_name': agencyName, 'marketing': marketing,
          });
          if (res.data is Map) data = Map<String, dynamic>.from(res.data as Map);
        } on FunctionException catch (e) {
          if (e.details is Map) data = Map<String, dynamic>.from(e.details as Map);
        }
        final err = data['error'] as String?;
        if (err != null) {
          throw AppException(
              switch (err) {
                'email_exists' => 'This email already has a Zumi account. Sign in with it, or use another email.',
                'bad_email' => 'Please enter a valid email address.',
                'bad_name' => 'Please enter your name.',
                'PHONE_TAKEN' => 'This number is already confirmed on another Zumi account.',
                'CODE_EXPIRED' => 'The code expired. Tap the button again.',
                _ => 'Something went wrong. Please try again.',
              },
              code: err);
        }
        final hash = data['token_hash'] as String?;
        if (hash == null) throw AppException('Something went wrong. Please try again.');
        await _db.auth.verifyOTP(type: OtpType.magiclink, tokenHash: hash);
        return data['existing'] == true;
      });

  @override
  Future<({bool pending, String? email})> myEmailCheck() async {
    try {
      final r = Map<String, dynamic>.from(await _db.rpc('my_email_check') as Map);
      return (pending: r['pending'] == true, email: r['email'] as String?);
    } catch (_) {
      return (pending: false, email: null); // база ещё без 051
    }
  }

  @override
  Future<String> sendEmailCheck() => _guard(() async {
        try {
          final res = await _db.functions.invoke('email-verify');
          final data = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : const <String, dynamic>{};
          return (data['email'] as String?) ?? '';
        } on FunctionException catch (e) {
          final d = e.details is Map ? Map<String, dynamic>.from(e.details as Map) : const <String, dynamic>{};
          throw AppException(d['error'] == 'too_many'
              ? 'We already sent a few links. Please check your inbox (and spam) or try again in an hour.'
              : 'Could not send the email. Please try again later.');
        }
      });

  @override
  Future<String> confirmEmailCheck(String token) async {
    try {
      return (await _db.rpc('confirm_email_check', params: {'p_token': token}))?.toString() ?? 'invalid';
    } catch (_) {
      return 'invalid';
    }
  }

  @override
  Future<String> phoneLoginStatus(String code, String secret) async =>
      (await _db.rpc('phone_login_status', params: {'p_code': code, 'p_secret': secret}))?.toString() ?? 'expired';

  @override
  Future<void> finishPhoneLogin(String code, String secret) => _guard(() async {
        final FunctionResponse res;
        try {
          res = await _db.functions.invoke('phone-login', body: {'code': code, 'secret': secret});
        } on FunctionException catch (_) {
          throw AppException('The sign-in code expired. Please try again.', code: 'EXPIRED');
        }
        final data = res.data is Map ? Map<String, dynamic>.from(res.data as Map) : const <String, dynamic>{};
        final hash = data['token_hash'] as String?;
        if (hash == null) throw AppException('The sign-in code expired. Please try again.', code: 'EXPIRED');
        await _db.auth.verifyOTP(type: OtpType.magiclink, tokenHash: hash);
      });

  @override
  Future<({String code, String? waNumber, String? smsNumber})> startPhoneCode({String? via}) => _guard(() async {
        _requireUserId();
        try {
          final r = Map<String, dynamic>.from(
              await _db.rpc('start_phone_code', params: {if (via != null) 'p_via': via}) as Map);
          return (code: r['code'] as String, waNumber: r['number'] as String?, smsNumber: r['sms_number'] as String?);
        } on PostgrestException catch (e) {
          // база ещё без 048 — по-старому, только WhatsApp
          if (e.code != 'PGRST202' && !(e.message.contains('start_phone_code'))) rethrow;
          final r = Map<String, dynamic>.from(await _db.rpc('start_whatsapp_verification') as Map);
          return (code: r['code'] as String, waNumber: r['number'] as String?, smsNumber: null);
        }
      });

  @override
  Future<({String code, String number})> startWhatsAppVerification() => _guard(() async {
        _requireUserId();
        final r = Map<String, dynamic>.from(await _db.rpc('start_whatsapp_verification') as Map);
        return (code: r['code'] as String, number: r['number'] as String);
      });

  @override
  Future<Map<String, dynamic>> appFlags() async {
    try {
      return Map<String, dynamic>.from(await _db.rpc('app_flags') as Map);
    } catch (_) {
      return const {}; // нет связи — остаётся как было (всё лишнее выключено)
    }
  }

  @override
  Future<void> sendAppFeedback({required int rating, required List<String> issues, String? comment}) => _guard(() async {
        await _db.rpc('send_app_feedback', params: {
          'p_rating': rating,
          'p_issues': issues,
          'p_comment': comment,
          'p_platform': AppConfig.platform,
          'p_version': AppConfig.appVersion,
          'p_device': await DeviceId.get(),
        });
      });

  @override
  Future<AppFeedbackReport> ownerAppFeedback(int days) => _guard(() async {
        final res = await _db.rpc('owner_app_feedback', params: {'p_days': days});
        return AppFeedbackReport.fromMap(Map<String, dynamic>.from(res as Map));
      });

  @override
  Future<(bool, int)> promotionStatus() => _guard(() async {
        final m = Map<String, dynamic>.from(await _db.rpc('admin_promotion_status') as Map);
        return ((m['enabled'] as bool?) ?? false, ((m['live_campaigns'] as num?) ?? 0).toInt());
      });

  @override
  Future<(bool, int)> adsStatus() => _guard(() async {
        final m = Map<String, dynamic>.from(await _db.rpc('admin_promotion_status') as Map);
        return ((m['ads_enabled'] as bool?) ?? false, ((m['live_ads'] as num?) ?? 0).toInt());
      });

  @override
  Future<(bool, int)> roomsStatus() => _guard(() async {
        final flags = Map<String, dynamic>.from(await _db.rpc('app_flags') as Map);
        final res = await _db.from('property_feed').select('id').eq('property_type', 'room').eq('status', 'active')
            .count(CountOption.exact);
        return ((flags['rooms'] as bool?) ?? false, res.count);
      });

  @override
  Future<void> setRoomsEnabled(bool on) => _guard(() async {
        await _db.rpc('admin_set_setting', params: {'p_key': 'rooms_enabled', 'p_value': '$on'});
        Features.rooms = on;
      });

  @override
  Future<void> setAdsEnabled(bool on) => _guard(() async {
        await _db.rpc('admin_set_setting', params: {'p_key': 'ads_enabled', 'p_value': '$on'});
        Features.ads = on;
      });

  @override
  Future<void> setPromotionEnabled(bool on) => _guard(() async {
        await _db.rpc('admin_set_setting', params: {'p_key': 'promotion_enabled', 'p_value': '$on'});
        Features.promotion = on;
      });

  @override
  Future<int> listingsToConfirm() async {
    if (_db.auth.currentUser == null) return 0;
    try {
      return ((await _db.rpc('my_listings_to_confirm')) as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  @override
  Future<void> confirmListing(String propertyId) => _guard(() async {
        await _db.rpc('confirm_listing', params: {'pid': propertyId});
      });

  // ---------------- поддержка ----------------
  @override
  Future<List<SupportTicket>> myTickets() => _guard(() async {
        final uid = _requireUserId();
        final rows = await _db.from('ticket_feed').select().eq('user_id', uid).order('last_message_at', ascending: false);
        return rows.map(SupportTicket.fromMap).toList();
      });

  @override
  Future<String> openTicket({
    required String category,
    required String subject,
    required String message,
    String? helpArticleId,
  }) =>
      _guard(() async {
        final uid = _requireUserId();
        final t = await _db
            .from('support_tickets')
            .insert({
              'user_id': uid,
              'category': category,
              'subject': subject.trim(),
              if (helpArticleId != null) 'help_article_id': helpArticleId,
            })
            .select('id')
            .single();
        final id = t['id'] as String;
        await _db.from('support_messages').insert({'ticket_id': id, 'sender_id': uid, 'body': message.trim()});
        return id;
      });

  @override
  Stream<List<SupportMessage>> ticketMessages(String ticketId) => _db
      .from('support_messages')
      .stream(primaryKey: ['id'])
      .eq('ticket_id', ticketId)
      .order('created_at', ascending: true)
      .map((rows) => rows.map(SupportMessage.fromMap).toList());

  @override
  Future<void> sendTicketMessage(String ticketId, String body, {bool asStaff = false}) => _guard(() async {
        final uid = _requireUserId();
        await _db.from('support_messages').insert({
          'ticket_id': ticketId,
          'sender_id': uid,
          'body': body.trim(),
          'is_staff': asStaff,
        });
      });

  // ---------------- отзывы ----------------
  static final _uuidRe = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
  static bool _isUuid(String s) => _uuidRe.hasMatch(s);

  @override
  Future<List<Review>> reviewsAbout(String userId) => _guard(() async {
        if (!_isUuid(userId)) return const <Review>[]; // демо-автор без аккаунта
        final rows = await _db
            .from('review_feed')
            .select()
            .eq('target_id', userId)
            .eq('status', 'published')
            .order('created_at', ascending: false)
            .limit(50);
        return rows.map(Review.fromMap).toList();
      });

  @override
  Future<Rating> ratingOf(String userId) => _guard(() async {
        if (!_isUuid(userId)) return const Rating(0, 0);
        final res = await _db.rpc('rating_of', params: {'uid': userId}) as List;
        if (res.isEmpty) return const Rating(0, 0);
        final r = res.first as Map<String, dynamic>;
        return Rating(((r['avg_rating'] as num?) ?? 0).toDouble(), ((r['reviews_count'] as num?) ?? 0).toInt());
      });

  @override
  Future<void> writeReview({required String targetId, required int rating, String? body, String? propertyId}) =>
      _guard(() async {
        final uid = _requireUserId();
        try {
          await _db.from('reviews').insert({
            'target_id': targetId,
            'author_id': uid,
            'rating': rating,
            'body': body?.trim(),
            'property_id': propertyId,
          });
        } on PostgrestException catch (e) {
          if (e.code == '23505') throw AppException('You have already reviewed this person');
          if (e.code == '23514') throw AppException('You cannot review yourself');
          rethrow;
        }
      });

  @override
  Future<void> flagReview(String reviewId) => _guard(() async {
        _requireUserId();
        await _db.rpc('flag_review', params: {'rid': reviewId});
      });

  // ---------------- кабинет команды ----------------
  @override
  Future<AdminStats> adminStats() => _guard(() async {
        final res = await _db.rpc('admin_stats');
        return AdminStats.fromMap(Map<String, dynamic>.from(res as Map));
      });

  @override
  Future<List<AccountItem>> adminAccounts({bool onlyNew = true}) => _guard(() async {
        final rows = await _db.rpc('admin_accounts', params: {'only_new': onlyNew}) as List;
        return rows.map((r) => AccountItem.fromMap(Map<String, dynamic>.from(r as Map))).toList();
      });

  @override
  Future<void> adminReviewAccount(String userId, String action, {String? note}) => _guard(() async {
        await _db.rpc('admin_review_account', params: {'uid': userId, 'p_action': action, 'p_note': note});
      });

  // ---------------- помощь ----------------
  @override
  Future<List<HelpArticle>> helpArticles() => _guard(() async {
        var q = _db.from('help_articles').select().eq('published', true);
        if (!kIsWeb) q = q.eq('web_only', false); // правила Apple и Google: про оплату — только на сайте
        final rows = await q.order('category').order('sort').order('title');
        return rows.map(HelpArticle.fromMap).toList();
      });

  @override
  Future<void> voteHelp(String articleId, bool helpful, {String? comment}) => _guard(() async {
        await _db.rpc('vote_help', params: {
          'aid': articleId,
          'p_helpful': helpful,
          'p_comment': comment,
          'device': await DeviceId.get(),
        });
      });

  @override
  Future<List<HelpArticle>> adminHelpArticles() => _guard(() async {
        final rows = await _db.from('help_articles').select().order('category').order('sort').order('title');
        return rows.map(HelpArticle.fromMap).toList();
      });

  @override
  Future<HelpArticle> adminSaveHelpArticle(HelpArticle a, {bool isNew = false}) => _guard(() async {
        final row = isNew
            ? await _db.from('help_articles').insert(a.toMap()).select().single()
            : await _db.from('help_articles').update(a.toMap()).eq('id', a.id).select().single();
        return HelpArticle.fromMap(row);
      });

  @override
  Future<void> adminDeleteHelpArticle(String id) => _guard(() async {
        await _db.from('help_articles').delete().eq('id', id);
      });

  @override
  Future<List<HelpRating>> adminHelpRatings() => _guard(() async {
        final rows = await _db.rpc('admin_help_ratings') as List;
        return rows.map((r) => HelpRating.fromMap(Map<String, dynamic>.from(r as Map))).toList();
      });

  // ---------------- команда и статистика ----------------
  @override
  Future<List<TeamMember>> adminTeam() => _guard(() async {
        final rows = await _db.rpc('admin_team') as List;
        return rows.map((r) => TeamMember.fromMap(Map<String, dynamic>.from(r as Map))).toList();
      });

  @override
  Future<void> adminSetTeam(String email, String? level) => _guard(() async {
        await _db.rpc('admin_set_team', params: {'p_email': email.trim(), 'p_level': level});
      });

  @override
  Future<Dashboard> ownerDashboard(String period) => _guard(() async {
        final res = await _db.rpc('owner_dashboard', params: {'p_period': period});
        return Dashboard.fromMap(Map<String, dynamic>.from(res as Map));
      });

  @override
  Future<void> logVisit() async {
    try {
      await _db.rpc('log_visit', params: {
        'device': await DeviceId.get(),
        'p_platform': AppConfig.platform,
        'p_version': AppConfig.appVersion,
      });
    } catch (_) {/* статистика не должна мешать */}
  }

  @override
  Future<void> logError(String message) async {
    try {
      await _db.rpc('log_error', params: {
        'p_platform': AppConfig.platform,
        'p_version': AppConfig.appVersion,
        'p_message': message,
      });
    } catch (_) {/* не критично */}
  }

  @override
  Future<List<AdReportItem>> ownerAdReport(int days) => _guard(() async {
        final res = await _db.rpc('owner_ad_report', params: {'p_days': days}) as List? ?? const [];
        return res.map((r) => AdReportItem.fromMap(Map<String, dynamic>.from(r as Map))).toList();
      });

  @override
  Future<DevStats> devStats(int days) => _guard(() async {
        final res = await _db.rpc('dev_stats', params: {'p_days': days});
        return DevStats.fromMap(Map<String, dynamic>.from(res as Map));
      });

  // ---------- умная подстройка («For you») ----------
  @override
  Future<void> trackInterest(String kind, {String? propertyId, Map<String, dynamic>? filters}) async {
    if (!Features.personalize || Features.personalizeOff) return;
    try {
      await _db.rpc('track_interest', params: {
        'p_device': await DeviceId.get(),
        'p_kind': kind,
        'p_property': propertyId,
        'p_filters': filters,
      });
    } catch (_) {/* подстройка никогда не мешает сайту */}
  }

  @override
  Future<List<Recommended>> recommendForMe({int limit = 12}) async {
    if (!Features.personalize || Features.personalizeOff) return const [];
    try {
      final rows = (await _db.rpc('recommend_for_me', params: {'p_device': await DeviceId.get(), 'p_limit': limit})
              as List?) ??
          const [];
      final reasons = <String, String>{
        for (final r in rows) (r as Map)['id'] as String: (r['reason'] as String?) ?? '',
      };
      if (reasons.isEmpty) return const [];
      final props = await byIds(reasons.keys.toList());
      return [for (final p in props) Recommended(p, reasons[p.id] ?? '')];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<Map<String, dynamic>> myInterests() async {
    try {
      final res = await _db.rpc('my_interests', params: {'p_device': await DeviceId.get()});
      return Map<String, dynamic>.from((res as Map?) ?? const {});
    } catch (_) {
      return const {'ready': false};
    }
  }

  @override
  Future<void> mergeDeviceInterests() async {
    try {
      await _db.rpc('merge_device_interests', params: {'p_device': await DeviceId.get()});
    } catch (_) {}
  }

  @override
  Future<void> resetInterests() async {
    try {
      await _db.rpc('reset_my_interests', params: {'p_device': await DeviceId.get()});
    } catch (_) {}
  }

  @override
  Future<void> setPersonalize(bool on) async {
    try {
      if (currentUser != null) await _db.rpc('set_personalize', params: {'p_on': on});
      if (!on) await _db.rpc('reset_my_interests', params: {'p_device': await DeviceId.get()});
    } catch (_) {}
  }

  /// Счётчики поиска: только какие фильтры выбирали (без людей)
  Future<void> _logSearch(SearchFilters f) async {
    // умная подстройка: что человек ищет (тип сделки, тип, район, бюджет, спальни)
    trackInterest('search', filters: {
      if (f.dealType != null) 'deal': f.dealType!.name,
      if (f.propertyType != null) 'type': f.propertyType!.name,
      if (f.areaId != null) 'area_id': f.areaId,
      if (f.maxPrice != null) 'max_price': f.maxPrice,
      if (f.maxPrice != null) 'currency': f.currency,
      if (f.minBedrooms != null) 'beds': f.minBedrooms,
    });
    final p = <String, String>{
      if (f.areaId != null) 'area': '${f.areaId}',
      if (f.query.trim().isNotEmpty) 'query': f.query.trim(),
      if (f.dealType != null) 'deal': f.dealType!.name,
      if (f.propertyType != null) 'type': f.propertyType!.name,
      if (f.minBedrooms != null) 'beds': '${f.minBedrooms}+',
      if (f.maxPrice != null) 'price': 'up to ${f.maxPrice!.round()} ${f.currency}',
      if (f.onlyVerified) 'verified': 'yes',
    };
    if (p.isEmpty) return;
    try {
      await _db.rpc('log_search', params: {'p': p});
    } catch (_) {/* не критично */}
  }

  @override
  Future<int> adminPurgeDocs() async {
    var total = 0;
    try {
      for (var round = 0; round < 10; round++) {
        final names = ((await _db.rpc('docs_purge_list')) as List? ?? const []).cast<String>();
        if (names.isEmpty) break;
        await _db.storage.from('verification-docs').remove(names);
        await _db.rpc('docs_purge_done', params: {'names': names});
        total += names.length;
      }
    } catch (_) {/* не критично: повторим при следующем открытии кабинета или ежедневной уборкой */}
    return total;
  }

  @override
  Future<void> adminSetRequireLicence(bool on) => _guard(() async {
        await _db.rpc('admin_set_setting', params: {'p_key': 'require_licence_to_publish', 'p_value': '$on'});
      });

  @override
  Future<List<LicenceItem>> adminLicenceQueue() => _guard(() async {
        final rows = await _db
            .from('profiles')
            .select('id, full_name, agent_licence_no')
            .not('agent_licence_no', 'is', null)
            .isFilter('licence_verified_at', null)
            .limit(100);
        return rows
            .map((r) => LicenceItem(
                  userId: r['id'] as String,
                  userName: r['full_name'] as String?,
                  licenceNo: r['agent_licence_no'] as String,
                ))
            .toList();
      });

  @override
  Future<void> adminReviewLicence(String userId, bool approve, {String? note}) => _guard(() async {
        await _db.rpc('admin_review_licence', params: {'uid': userId, 'approve': approve, 'p_note': note});
      });

  @override
  Future<void> becomeAgent({String? licenceNo}) => _guard(() async {
        await _db.rpc('become_agent', params: {'p_licence': licenceNo});
        await refreshUser();
      });

  @override
  Future<String> adminSetAccountType(String email, String type) => _guard(() async =>
      await _db.rpc('admin_set_account_type', params: {'p_email': email, 'p_type': type}) as String);

  // ---------- агентства ----------
  @override
  Future<String> createAgency({required String name, String? firmLicenceNo, String? phone}) => _guard(() async {
        final id = await _db.rpc('create_agency', params: {'p_name': name, 'p_firm_no': firmLicenceNo, 'p_phone': phone});
        await refreshUser();
        return id as String;
      });

  @override
  Future<void> updateAgency({required String name, String? firmLicenceNo, String? phone, String? about}) =>
      _guard(() async {
        await _db.rpc('update_agency',
            params: {'p_name': name, 'p_firm_no': firmLicenceNo, 'p_phone': phone, 'p_about': about});
      });

  @override
  Future<AgencyPage?> agencyPage(String agencyId) => _guard(() async {
        final r = await _db.rpc('agency_page', params: {'p_id': agencyId});
        if (r == null) return null;
        return AgencyPage.fromMap(Map<String, dynamic>.from(r as Map));
      });

  @override
  Future<List<Property>> agencyListings(AgencyPage a) => _guard(() async {
        final ids = a.members.map((m) => m.id).toList();
        if (ids.isEmpty) return const <Property>[];
        final rows = await _db
            .from('property_feed')
            .select()
            .inFilter('owner_id', ids)
            .eq('status', 'active')
            .order('created_at', ascending: false)
            .limit(120);
        return rows.map(Property.fromMap).toList();
      });

  @override
  Future<String> agencyInvite() => _guard(() async => await _db.rpc('agency_invite') as String);

  @override
  Future<AgencyInviteInfo?> agencyInviteInfo(String code) => _guard(() async {
        final r = await _db.rpc('agency_invite_info', params: {'p_code': code});
        if (r == null) return null;
        final m = Map<String, dynamic>.from(r as Map);
        return AgencyInviteInfo(
            agencyId: m['agency_id'] as String, name: m['name'] as String, valid: (m['valid'] as bool?) ?? false);
      });

  @override
  Future<List<AlsoOffered>> alsoOffered(String propertyId) async {
    try {
      final rows = await _db.rpc('also_offered', params: {'p_id': propertyId}) as List;
      return rows.map((r) => AlsoOffered.fromMap(Map<String, dynamic>.from(r as Map))).toList();
    } catch (_) {
      return const []; // база ещё без 042
    }
  }

  @override
  Future<bool> conversationWarning(String conversationId) async {
    try {
      return (await _db.rpc('conversation_warning', params: {'p_conv': conversationId}) as bool?) ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<RiskItem>> adminRiskList() => _guard(() async {
        final rows = await _db.rpc('admin_risk_list', params: {'p_limit': 200}) as List;
        return rows.map((r) => RiskItem.fromMap(Map<String, dynamic>.from(r as Map))).toList();
      });

  @override
  Future<void> adminRiskAction(String propertyId, String action, {String? note}) => _guard(() async {
        await _db.rpc('admin_risk_action', params: {'p_property': propertyId, 'p_action': action, 'p_note': note});
      });

  @override
  Future<RiskSettings> adminRiskSettings() => _guard(() async {
        final r = Map<String, dynamic>.from(await _db.rpc('admin_risk_settings') as Map);
        return RiskSettings(
          config: Map<String, num>.from((r['config'] as Map).map((k, v) => MapEntry(k as String, v as num))),
          stopWords: (r['stop_words'] as String?) ?? '',
        );
      });

  @override
  Future<void> adminSetRiskSettings(Map<String, num> config, String stopWords) => _guard(() async {
        await _db.rpc('admin_set_risk_settings', params: {'p_config': config, 'p_stop_words': stopWords});
      });

  @override
  Future<int> adminRiskRecalc() => _guard(() async => ((await _db.rpc('risk_recalc_recent')) as num?)?.toInt() ?? 0);

  @override
  Future<InviteInfo> myInvite() => _guard(() async {
        final r = await _db.rpc('my_invite');
        return InviteInfo.fromMap(Map<String, dynamic>.from(r as Map));
      });

  @override
  Future<bool> claimInvite(String code) async {
    try {
      return (await _db.rpc('claim_invite', params: {'p_code': code}) as bool?) ?? false;
    } catch (_) {
      return false; // база ещё без 041 — не мешаем
    }
  }

  @override
  Future<CatalogInfo> myCatalog() => _guard(() async {
        final r = await _db.rpc('my_catalog');
        return CatalogInfo.fromMap(Map<String, dynamic>.from(r as Map));
      });

  @override
  Future<String> setMyCatalog({required String slug, String? bio, String? areas, required bool publicContact}) =>
      _guard(() async {
        final s = await _db.rpc('set_my_catalog', params: {
          'p_slug': slug.trim().toLowerCase(),
          'p_bio': bio,
          'p_areas': areas,
          'p_public_contact': publicContact,
        }) as String;
        await refreshUser();
        return s;
      });

  @override
  Future<String> joinAgency(String code) => _guard(() async {
        final id = await _db.rpc('join_agency', params: {'p_code': code}) as String;
        await refreshUser();
        return id;
      });

  @override
  Future<void> leaveAgency() => _guard(() async {
        await _db.rpc('leave_agency');
        await refreshUser();
      });

  @override
  Future<void> agencyRemoveMember(String userId) =>
      _guard(() async => _db.rpc('agency_remove_member', params: {'p_user': userId}));

  @override
  Future<List<AgencyAdminItem>> adminAgencies() => _guard(() async {
        try {
          final rows = await _db.rpc('admin_agencies') as List;
          return rows.map((r) => AgencyAdminItem.fromMap(Map<String, dynamic>.from(r as Map))).toList();
        } on PostgrestException catch (e) {
          if (e.code == 'PGRST202') return const <AgencyAdminItem>[]; // база ещё без 034
          rethrow;
        }
      });

  @override
  Future<void> adminVerifyAgency(String agencyId, bool ok) =>
      _guard(() async => _db.rpc('admin_verify_agency', params: {'p_id': agencyId, 'p_ok': ok}));

  @override
  Future<List<SuspectOwner>> adminSuspectOwners() => _guard(() async {
        try {
          final rows = await _db.rpc('admin_suspect_owners') as List;
          return rows.map((r) => SuspectOwner.fromMap(Map<String, dynamic>.from(r as Map))).toList();
        } on PostgrestException catch (e) {
          if (e.code == 'PGRST202') return const <SuspectOwner>[]; // база ещё без 033
          rethrow;
        }
      });

  @override
  Future<List<ReportItem>> adminReports({bool onlyNew = true}) => _guard(() async {
        var q = _db.from('admin_report_queue').select();
        if (onlyNew) q = q.eq('status', 'new');
        final rows = await q.order('created_at', ascending: false).limit(100);
        return rows.map(ReportItem.fromMap).toList();
      });

  @override
  Future<void> adminResolveReport(String id, String action, {String? note}) => _guard(() async {
        await _db.rpc('admin_resolve_report', params: {'rep_id': id, 'p_action': action, 'p_note': note});
      });

  @override
  Future<void> adminRestoreListing(String propertyId) => _guard(() async {
        await _db.rpc('admin_restore_listing', params: {'pid': propertyId});
      });

  @override
  Future<List<SupportTicket>> adminTickets({String? status}) => _guard(() async {
        var q = _db.from('ticket_feed').select();
        if (status != null) q = q.eq('status', status);
        final rows = await q.order('last_message_at', ascending: false).limit(100);
        return rows.map(SupportTicket.fromMap).toList();
      });

  @override
  Future<void> adminSetTicketStatus(String id, String status) => _guard(() async {
        await _db.rpc('admin_set_ticket_status', params: {'tid': id, 'new_status': status});
      });

  @override
  Future<List<Review>> adminReviews({bool flaggedOnly = false}) => _guard(() async {
        var q = _db.from('review_feed').select();
        if (flaggedOnly) q = q.gt('flags_count', 0);
        final rows = await q.order('created_at', ascending: false).limit(100);
        return rows.map(Review.fromMap).toList();
      });

  @override
  Future<void> adminModerateReview(String id, String action, {String? reply}) => _guard(() async {
        await _db.rpc('admin_moderate_review', params: {'rid': id, 'p_action': action, 'p_reply': reply});
      });

  @override
  Future<List<AuditEntry>> adminAudit() => _guard(() async {
        final rows = await _db.from('admin_audit_feed').select().order('id', ascending: false).limit(100);
        return rows.map(AuditEntry.fromMap).toList();
      });

  // ---------------- продвижение ----------------
  static const _campaignBucket = 'campaign-images';

  @override
  Future<List<Campaign>> myCampaigns() => _guard(() async {
        final uid = _requireUserId();
        final rows = await _db.from('campaigns').select().eq('owner_id', uid).order('created_at', ascending: false);
        return rows.map(Campaign.fromMap).toList();
      });

  @override
  Future<Campaign> createCampaign(CampaignDraft d) => _guard(() async {
        final uid = _requireUserId();
        String? imageUrl;
        if (d.image != null) {
          final path = '$uid/${DateTime.now().millisecondsSinceEpoch}.jpg';
          final store = _db.storage.from(_campaignBucket);
          await store.uploadBinary(path, d.image!, fileOptions: const FileOptions(contentType: 'image/jpeg'));
          imageUrl = store.getPublicUrl(path);
        }
        final row = await _db
            .from('campaigns')
            .insert({
              'owner_id': uid,
              'property_id': d.property!.id,
              'advertiser': d.advertiser.trim(),
              'contact': d.contact.trim().isEmpty ? null : d.contact.trim(),
              'placement': d.placement,
              'image_url': imageUrl,
              'starts_on': isoDay(d.startsOn!),
              'ends_on': isoDay(d.endsOn!),
            })
            .select()
            .single();
        return Campaign.fromMap(row);
      });

  @override
  Future<void> setCampaignStatus(String id, String status) => _guard(() async {
        await _db.from('campaigns').update({'status': status}).eq('id', id);
      });

  @override
  Future<CampaignStats> campaignStats(String id) => _guard(() async {
        final rows = await _db
            .from('campaign_stats')
            .select('day, views, clicks, calls, messages')
            .eq('campaign_id', id)
            .order('day');
        return CampaignStats([
          for (final r in rows)
            CampaignDay(DateTime.parse(r['day'] as String), (r['views'] as num).toInt(), (r['clicks'] as num).toInt(),
                ((r['calls'] as num?) ?? 0).toInt(), ((r['messages'] as num?) ?? 0).toInt()),
        ]);
      });

  @override
  Future<List<(Campaign, Property)>> liveCampaigns(String placement, {SearchFilters? filters}) async {
    if (!Features.promotion) return const []; // продвижение выключено владельцем
    try {
      final today = isoDay(DateTime.now());
      final rows = await _db
          .from('campaigns')
          .select()
          .eq('placement', placement)
          .eq('status', 'active')
          .eq('review_status', 'approved')
          .lte('starts_on', today)
          .gte('ends_on', today)
          .limit(30);
      final campaigns = rows.map(Campaign.fromMap).toList();
      if (campaigns.isEmpty) return const [];
      final props = {for (final p in await byIds(campaigns.map((c) => c.propertyId).toSet().toList())) p.id: p};
      final out = <(Campaign, Property)>[
        for (final c in campaigns)
          if (props[c.propertyId] != null && campaignFits(props[c.propertyId]!, filters)) (c, props[c.propertyId]!),
      ]..shuffle(); // честная ротация, если кампаний больше, чем мест
      return out;
    } catch (_) {
      return const []; // реклама не должна ломать ленту
    }
  }

  @override
  Future<void> logCampaignEvent(String campaignId, String kind) async {
    try {
      await _db.rpc('log_campaign_event', params: {'cid': campaignId, 'kind': kind, 'device': await DeviceId.get()});
    } catch (_) {/* не критично */}
  }

  // ---------------- реклама ----------------
  @override
  Future<List<Ad>> liveAds(String placement) async {
    if (!Features.ads) return const []; // баннеры выключены владельцем
    try {
      final today = isoDay(DateTime.now());
      final rows = await _db
          .from('ads')
          .select()
          .eq('placement', placement)
          .eq('status', 'active')
          .lte('starts_on', today)
          .gte('ends_on', today)
          .limit(10);
      return rows.map(Ad.fromMap).toList()..shuffle();
    } catch (_) {
      return const []; // реклама не должна ломать экран
    }
  }

  @override
  Future<void> logAdEvent(String adId, String kind) async {
    try {
      await _db.rpc('log_ad_event', params: {'aid': adId, 'kind': kind, 'device': await DeviceId.get()});
    } catch (_) {/* не критично */}
  }

  @override
  Future<List<Ad>> adminAds() => _guard(() async {
        final rows = await _db.from('ads').select().order('created_at', ascending: false).limit(200);
        return rows.map(Ad.fromMap).toList();
      });

  @override
  Future<Ad> adminSaveAd(AdDraft d, {required bool launch}) => _guard(() async {
        _requireUserId();
        var imageUrl = d.imageUrl;
        if (d.image != null) {
          final path = 'ads/${DateTime.now().millisecondsSinceEpoch}.jpg';
          final store = _db.storage.from('ad-images');
          await store.uploadBinary(path, d.image!, fileOptions: const FileOptions(contentType: 'image/jpeg'));
          imageUrl = store.getPublicUrl(path);
        }
        final today = DateTime.now();
        final values = {
          'advertiser': d.advertiser.trim(),
          'title': d.title.trim(),
          'target_type': d.targetType,
          'target': d.target.trim(),
          'placement': d.placement,
          'image_url': imageUrl,
          'starts_on': isoDay(d.startsOn ?? today),
          'ends_on': isoDay(d.endsOn ?? today.add(const Duration(days: 6))),
          'status': launch ? 'active' : 'draft',
        };
        final row = d.id == null
            ? await _db.from('ads').insert({...values, 'created_by': _db.auth.currentUser?.id}).select().single()
            : await _db.from('ads').update(values).eq('id', d.id!).select().single();
        return Ad.fromMap(row);
      });

  @override
  Future<void> adminSetAdStatus(String id, String status) => _guard(() async {
        await _db.from('ads').update({'status': status}).eq('id', id);
      });

  @override
  Future<CampaignStats> adStats(String id) => _guard(() async {
        final rows = await _db.from('ad_stats').select('day, views, clicks').eq('ad_id', id).order('day');
        return CampaignStats([
          for (final r in rows)
            CampaignDay(DateTime.parse(r['day'] as String), (r['views'] as num).toInt(), (r['clicks'] as num).toInt()),
        ]);
      });

  @override
  Future<List<Property>> adminPendingListings() => _guard(() async {
        final rows = await _db.from('property_feed').select().eq('status', 'pending').order('created_at').limit(100);
        return rows.map(Property.fromMap).toList();
      });

  @override
  void trackClick(String kind, {String? target}) {
    () async {
      try {
        await _db.rpc('track_click', params: {'p_kind': kind, 'p_target': target, 'p_device': await DeviceId.get()});
      } catch (_) {/* счётчик не важнее действия человека */}
    }();
  }

  @override
  Future<List<Property>> adminNewListings({int days = 14}) => _guard(() async {
        final List ids;
        try {
          ids = await _db.rpc('admin_new_listings', params: {'p_days': days}) as List? ?? const [];
        } catch (_) {
          return const <Property>[]; // миграция 046 ещё не запущена — списка просто нет
        }
        if (ids.isEmpty) return const <Property>[];
        final rows = await _db
            .from('property_feed')
            .select()
            .inFilter('id', [for (final i in ids) i.toString()])
            .order('created_at', ascending: false);
        return rows.map(Property.fromMap).toList();
      });

  @override
  Future<void> adminCheckListing(String id) => _guard(() async {
        await _db.rpc('admin_check_listing', params: {'pid': id});
      });

  @override
  Future<void> adminReviewListing(String id, bool approve, {String? note}) => _guard(() async {
        await _db.rpc('admin_review_listing', params: {'pid': id, 'approve': approve, 'p_note': note});
      });

  @override
  Future<List<PhoneWatcher>> adminPhoneWatchers({int days = 7}) => _guard(() async {
        final rows = await _db.rpc('admin_phone_watchers', params: {'days': days}) as List;
        return rows.map((r) => PhoneWatcher.fromMap(Map<String, dynamic>.from(r as Map))).toList();
      });

  @override
  Future<List<Property>> adminAgentListings(String agentId) => _guard(() async {
        final rows = await _db
            .from('property_feed')
            .select()
            .eq('owner_id', agentId)
            .eq('status', 'active')
            .order('created_at', ascending: false);
        return rows.map(Property.fromMap).toList();
      });

  @override
  Future<void> adminGrantPromotion(String agentId, String propertyId, int days, {String placement = 'search_top'}) =>
      _guard(() async {
        await _db.rpc('admin_grant_promotion',
            params: {'agent': agentId, 'pid': propertyId, 'days': days, 'p_placement': placement});
      });

  @override
  Future<List<(Campaign, Property?)>> adminPendingCampaigns() => _guard(() async {
        final rows = await _db
            .from('campaigns')
            .select()
            .eq('review_status', 'pending')
            .neq('status', 'stopped')
            .gte('ends_on', isoDay(DateTime.now()))
            .order('created_at')
            .limit(100);
        final list = rows.map(Campaign.fromMap).toList();
        final props = {
          for (final p in await byIds(list.map((c) => c.propertyId).toSet().toList())) p.id: p,
        };
        return [for (final c in list) (c, props[c.propertyId])];
      });

  @override
  Future<void> adminReviewCampaign(String id, bool approve, {String? note}) => _guard(() async {
        await _db.rpc('admin_review_campaign', params: {'cid': id, 'approve': approve, 'note': note});
      });

  @override
  Future<void> adminSetOtpTestMode(bool on) => _guard(() async {
        await _db.rpc('admin_set_otp_test_mode', params: {'p_on': on});
      });

  // ---------------- чаты ----------------
  @override
  Future<String> startConversation(String propertyId) => _guard(() async {
        _requireUserId();
        final id = await _db.rpc('start_conversation', params: {'pid': propertyId});
        trackInterest('contact', propertyId: propertyId);
        return id as String;
      });

  @override
  Future<List<Conversation>> conversations() => _guard(() async {
        _requireUserId();
        final rows = await _db.from('conversation_list').select().order('last_message_at', ascending: false);
        return rows.map(Conversation.fromMap).toList();
      });

  @override
  Stream<List<ChatMessage>> messages(String conversationId) => _db
      .from('messages')
      .stream(primaryKey: ['id'])
      .eq('conversation_id', conversationId)
      .order('created_at', ascending: true)
      .map((rows) => rows.map(ChatMessage.fromMap).toList());

  @override
  Future<int> unreadCount() async {
    if (_db.auth.currentUser == null) return 0;
    try {
      return ((await _db.rpc('my_unread_count')) as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0; // значок не должен ломать приложение
    }
  }

  @override
  Future<void> markChatRead(String conversationId) async {
    if (_db.auth.currentUser == null) return;
    try {
      await _db.rpc('mark_chat_read', params: {'cid': conversationId});
    } catch (_) {}
  }

  @override
  Stream<void> incomingMessages() {
    late final StreamController<void> ctrl;
    RealtimeChannel? ch;
    ctrl = StreamController<void>.broadcast(
      onListen: () {
        // RLS: приходят только сообщения из моих переписок
        ch = _db
            .channel('inbox-${DateTime.now().microsecondsSinceEpoch}')
            .onPostgresChanges(
              event: PostgresChangeEvent.insert,
              schema: 'public',
              table: 'messages',
              callback: (_) => ctrl.add(null),
            )
            .subscribe();
      },
      onCancel: () async {
        final c = ch;
        ch = null;
        if (c != null) await _db.removeChannel(c);
      },
    );
    return ctrl.stream;
  }

  @override
  Future<void> sendMessage(String conversationId, String body) => _guard(() async {
        final uid = _requireUserId();
        await _db.from('messages').insert({
          'conversation_id': conversationId,
          'sender_id': uid,
          'body': body.trim(),
        });
      });
}
