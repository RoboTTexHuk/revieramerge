import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as RevieraMath;
import 'dart:ui';

import 'package:appsflyer_sdk/appsflyer_sdk.dart'
    show AppsFlyerOptions, AppsflyerSdk;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, SystemUiOverlayStyle, SystemChrome;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as RevieraTimezoneData;
import 'package:timezone/timezone.dart' as RevieraTimezone;
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

// Если эти классы есть в main.dart – оставь импорт.
import 'main.dart' show MafiaHarbor, CaptainHarbor, BillHarbor;

// ============================================================================
// Reviera инфраструктура
// ============================================================================

class RevieraLogger {
  const RevieraLogger();

  void RevieraLogInfo(Object RevieraMessage) =>
      debugPrint('[DressRetroLogger] $RevieraMessage');

  void RevieraLogWarn(Object RevieraMessage) =>
      debugPrint('[DressRetroLogger/WARN] $RevieraMessage');

  void RevieraLogError(Object RevieraMessage) =>
      debugPrint('[DressRetroLogger/ERR] $RevieraMessage');
}

class RevieraVault {
  static final RevieraVault SharedInstance = RevieraVault._InternalConstructor();
  RevieraVault._InternalConstructor();
  factory RevieraVault() => SharedInstance;

  final RevieraLogger RevieraLoggerInstance = const RevieraLogger();
}

// ============================================================================
// Константы (статистика/кеш) — строки в кавычках не меняем
// ============================================================================

const String RevieraLoadedOnceKey = 'wheel_loaded_once';
const String RevieraStatEndpoint = 'https://getgame.portalroullete.bar/stat';
const String RevieraCachedFcmKey = 'wheel_cached_fcm';

// НОВОЕ: ключи для сохранения SafeArea и цвета в SharedPreferences
const String RevieraSafeAreaEnabledKey = 'safearea_enabled';
const String RevieraSafeAreaColorKey = 'safearea_color';

// ---------------- Bank constants ----------------

const Set<String> kRevieraBankSchemes = {
  'td',
  'rbc',
  'cibc',
  'scotiabank',
  'bmo',
  'bmodigitalbanking',
  'desjardins',
  'tangerine',
  'nationalbank',
  'simplii',
  'dominotoronto',
};

const Set<String> kRevieraBankDomains = {
  'td.com',
  'tdcanadatrust.com',
  'easyweb.td.com',
  'rbc.com',
  'royalbank.com',
  'online.royalbank.com',
  'cibc.com',
  'cibc.ca',
  'online.cibc.com',
  'scotiabank.com',
  'scotiaonline.scotiabank.com',
  'bmo.com',
  'bmo.ca',
  'bmodigitalbanking.com',
  'desjardins.com',
  'tangerine.ca',
  'nbc.ca',
  'nationalbank.ca',
  'simplii.com',
  'simplii.ca',
  'dominotoronto.com',
  'dominobank.com',
};

// ============================================================================
// Утилиты: RevieraKit
// ============================================================================

class RevieraKit {
  static bool RevieraLooksLikeBareMail(Uri RevieraUri) {
    final String RevieraScheme = RevieraUri.scheme;
    if (RevieraScheme.isNotEmpty) return false;
    final String RevieraRaw = RevieraUri.toString();
    return RevieraRaw.contains('@') && !RevieraRaw.contains(' ');
  }

  static Uri RevieraToMailto(Uri RevieraUri) {
    final String RevieraFull = RevieraUri.toString();
    final List<String> RevieraBits = RevieraFull.split('?');
    final String RevieraWho = RevieraBits.first;
    final Map<String, String> RevieraQuery =
    RevieraBits.length > 1 ? Uri.splitQueryString(RevieraBits[1]) : <String, String>{};
    return Uri(
      scheme: 'mailto',
      path: RevieraWho,
      queryParameters: RevieraQuery.isEmpty ? null : RevieraQuery,
    );
  }

  static Uri RevieraGmailize(Uri RevieraMailUri) {
    final Map<String, String> RevieraQp = RevieraMailUri.queryParameters;
    final Map<String, String> RevieraParams = <String, String>{
      'view': 'cm',
      'fs': '1',
      if (RevieraMailUri.path.isNotEmpty) 'to': RevieraMailUri.path,
      if ((RevieraQp['subject'] ?? '').isNotEmpty) 'su': RevieraQp['subject']!,
      if ((RevieraQp['body'] ?? '').isNotEmpty) 'body': RevieraQp['body']!,
      if ((RevieraQp['cc'] ?? '').isNotEmpty) 'cc': RevieraQp['cc']!,
      if ((RevieraQp['bcc'] ?? '').isNotEmpty) 'bcc': RevieraQp['bcc']!,
    };
    return Uri.https('mail.google.com', '/mail/', RevieraParams);
  }

  static String RevieraDigitsOnly(String RevieraSource) =>
      RevieraSource.replaceAll(RegExp(r'[^0-9+]'), '');
}

// ============================================================================
// Сервис открытия ссылок: RevieraLinker
// ============================================================================

class RevieraLinker {
  static Future<bool> RevieraOpen(Uri RevieraUri) async {
    try {
      if (await launchUrl(
        RevieraUri,
        mode: LaunchMode.inAppBrowserView,
      )) {
        return true;
      }
      return await launchUrl(
        RevieraUri,
        mode: LaunchMode.externalApplication,
      );
    } catch (RevieraError) {
      debugPrint('RevieraLinker error: $RevieraError; url=$RevieraUri');
      try {
        return await launchUrl(
          RevieraUri,
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        return false;
      }
    }
  }
}

// ============================================================================
// Bank helpers
// ============================================================================

bool RevieraIsBankScheme(Uri uri) {
  final String scheme = uri.scheme.toLowerCase();
  return kRevieraBankSchemes.contains(scheme);
}

bool RevieraIsBankDomain(Uri uri) {
  final String host = uri.host.toLowerCase();
  if (host.isEmpty) return false;

  for (final String bank in kRevieraBankDomains) {
    final String bankHost = bank.toLowerCase();
    if (host == bankHost || host.endsWith('.$bankHost')) {
      return true;
    }
  }
  return false;
}

Future<bool> RevieraOpenBank(Uri uri) async {
  try {
    if (RevieraIsBankScheme(uri)) {
      final bool ok = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      return ok;
    }

    if ((uri.scheme == 'http' || uri.scheme == 'https') &&
        RevieraIsBankDomain(uri)) {
      final bool ok = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      return ok;
    }
  } catch (e) {
    debugPrint('RevieraOpenBank error: $e; url=$uri');
  }
  return false;
}

// ============================================================================
// FCM Background Handler
// ============================================================================

@pragma('vm:entry-point')
Future<void> RevieraFcmBackgroundHandler(RemoteMessage RevieraMessage) async {
  debugPrint("Spin ID: ${RevieraMessage.messageId}");
  debugPrint("Spin Data: ${RevieraMessage.data}");
}

// ============================================================================
// RevieraDeviceProfile
// ============================================================================

class RevieraDeviceProfile {
  String? RevieraDeviceId;
  String? RevieraSessionId = 'wheel-one-off';
  String? RevieraPlatformKind;
  String? RevieraOsBuild;
  String? RevieraAppVersion;
  String? RevieraLocaleCode;
  String? RevieraTimezoneName;
  bool RevieraPushEnabled = true;

  String? RevieraBaseUserAgent;

  bool RevieraSafeAreaEnabled = false;
  String? RevieraSafeAreaColor;

  Future<void> RevieraInitialize() async {
    try {
      RevieraTimezoneData.initializeTimeZones();
    } catch (_) {}

    final DeviceInfoPlugin RevieraInfoPlugin = DeviceInfoPlugin();

    if (Platform.isAndroid) {
      final AndroidDeviceInfo RevieraAndroidInfo =
      await RevieraInfoPlugin.androidInfo;
      RevieraDeviceId = RevieraAndroidInfo.id;
      RevieraPlatformKind = 'android';
      RevieraOsBuild = RevieraAndroidInfo.version.release;
    } else if (Platform.isIOS) {
      final IosDeviceInfo RevieraIosInfo = await RevieraInfoPlugin.iosInfo;
      RevieraDeviceId = RevieraIosInfo.identifierForVendor;
      RevieraPlatformKind = 'ios';
      RevieraOsBuild = RevieraIosInfo.systemVersion;
    }

    final PackageInfo RevieraPackageInfo = await PackageInfo.fromPlatform();
    RevieraAppVersion = RevieraPackageInfo.version;
    RevieraLocaleCode = Platform.localeName.split('_').first;
    RevieraTimezoneName = RevieraTimezone.local.name;
    RevieraSessionId = 'wheel-${DateTime.now().millisecondsSinceEpoch}';
  }

  Map<String, dynamic> RevieraAsMap({String? RevieraFcmToken}) => <String, dynamic>{
    'fcm_token': RevieraFcmToken ?? 'missing_token',
    'device_id': RevieraDeviceId ?? 'missing_id',
    'app_name': 'joiler',
    'instance_id': RevieraSessionId ?? 'missing_session',
    'platform': RevieraPlatformKind ?? 'missing_system',
    'os_version': RevieraOsBuild ?? 'missing_build',
    'app_version': RevieraAppVersion ?? 'missing_app',
    'language': RevieraLocaleCode ?? 'en',
    'timezone': RevieraTimezoneName ?? 'UTC',
    'push_enabled': RevieraPushEnabled,
    'fthcashier': 'true',
    'safearea': RevieraSafeAreaEnabled,
    'safearea_color': RevieraSafeAreaColor ?? '',
    'base_ua': RevieraBaseUserAgent ?? '',
  };
}

// ============================================================================
// AppsFlyer шпион: RevieraSpy
// ============================================================================

class RevieraSpy {
  AppsFlyerOptions? RevieraOptions;
  AppsflyerSdk? RevieraSdk;

  String RevieraAppsFlyerUid = '';
  String RevieraAppsFlyerData = '';

  void RevieraStart({VoidCallback? RevieraOnUpdate}) {
    final AppsFlyerOptions RevieraOpts = AppsFlyerOptions(
      afDevKey: 'qsBLmy7dAXDQhowM8V3ca4',
      appId: '6756072063',
      showDebug: true,
      timeToWaitForATTUserAuthorization: 0,
    );

    RevieraOptions = RevieraOpts;
    RevieraSdk = AppsflyerSdk(RevieraOpts);

    RevieraSdk?.initSdk(
      registerConversionDataCallback: true,
      registerOnAppOpenAttributionCallback: true,
      registerOnDeepLinkingCallback: true,
    );

    RevieraSdk?.startSDK(
      onSuccess: () =>
          RevieraVault().RevieraLoggerInstance.RevieraLogInfo('WheelSpy started'),
      onError: (RevieraCode, RevieraMsg) => RevieraVault()
          .RevieraLoggerInstance
          .RevieraLogError('WheelSpy error $RevieraCode: $RevieraMsg'),
    );

    RevieraSdk?.onInstallConversionData((RevieraValue) {
      RevieraAppsFlyerData = RevieraValue.toString();
      RevieraOnUpdate?.call();
    });

    RevieraSdk?.getAppsFlyerUID().then((RevieraValue) {
      RevieraAppsFlyerUid = RevieraValue.toString();
      RevieraOnUpdate?.call();
    });
  }
}

// ============================================================================
// Мост для FCM токена: RevieraFcmBridge
// ============================================================================

class RevieraFcmBridge {
  final RevieraLogger RevieraLog = const RevieraLogger();
  String? RevieraToken;
  final List<void Function(String)> RevieraWaiters = <void Function(String)>[];

  String? get RevieraCurrentToken => RevieraToken;

  RevieraFcmBridge() {
    const MethodChannel('com.example.fcm/token')
        .setMethodCallHandler((MethodCall RevieraCall) async {
      if (RevieraCall.method == 'setToken') {
        final String RevieraTokenString = RevieraCall.arguments as String;
        if (RevieraTokenString.isNotEmpty) {
          RevieraSetToken(RevieraTokenString);
        }
      }
    });

    RevieraRestoreToken();
  }

  Future<void> RevieraRestoreToken() async {
    try {
      final SharedPreferences RevieraPrefs = await SharedPreferences.getInstance();
      final String? RevieraCached = RevieraPrefs.getString(RevieraCachedFcmKey);
      if (RevieraCached != null && RevieraCached.isNotEmpty) {
        RevieraSetToken(RevieraCached, RevieraNotify: false);
      }
    } catch (_) {}
  }

  Future<void> RevieraPersistToken(String RevieraNewToken) async {
    try {
      final SharedPreferences RevieraPrefs = await SharedPreferences.getInstance();
      await RevieraPrefs.setString(RevieraCachedFcmKey, RevieraNewToken);
    } catch (_) {}
  }

  void RevieraSetToken(
      String RevieraNewToken, {
        bool RevieraNotify = true,
      }) {
    RevieraToken = RevieraNewToken;
    RevieraPersistToken(RevieraNewToken);
    if (RevieraNotify) {
      for (final void Function(String) RevieraCallback
      in List<void Function(String)>.from(RevieraWaiters)) {
        try {
          RevieraCallback(RevieraNewToken);
        } catch (RevieraErr) {
          RevieraLog.RevieraLogWarn('fcm waiter error: $RevieraErr');
        }
      }
      RevieraWaiters.clear();
    }
  }

  Future<void> RevieraWaitForToken(
      Function(String RevieraTokenValue) RevieraOnToken,
      ) async {
    try {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if ((RevieraToken ?? '').isNotEmpty) {
        RevieraOnToken(RevieraToken!);
        return;
      }

      RevieraWaiters.add(RevieraOnToken);
    } catch (RevieraErr) {
      RevieraLog.RevieraLogError('wheelWaitToken error: $RevieraErr');
    }
  }
}

// ============================================================================
// RevieraLoader (лоадер)
// ============================================================================

class RevieraLoader extends StatefulWidget {
  const RevieraLoader({Key? key}) : super(key: key);

  @override
  State<RevieraLoader> createState() => _RevieraLoaderState();
}

class _RevieraLoaderState extends State<RevieraLoader>
    with SingleTickerProviderStateMixin {
  late AnimationController RevieraController;

  static const Color RevieraBackgroundColor = Color(0xFF05071B);

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.black,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
    ));
    RevieraController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();
  }

  @override
  void dispose() {
    RevieraController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: RevieraBackgroundColor,
      child: AnimatedBuilder(
        animation: RevieraController,
        builder: (BuildContext context, Widget? child) {
          final double RevieraPhase = RevieraController.value * 2 * RevieraMath.pi;
          return CustomPaint(
            painter: RevieraLoaderPainter(
              RevieraPhase: RevieraPhase,
            ),
            child: const SizedBox.expand(),
          );
        },
      ),
    );
  }
}

class RevieraLoaderPainter extends CustomPainter {
  final double RevieraPhase;

  RevieraLoaderPainter({
    required this.RevieraPhase,
  });

  @override
  void paint(Canvas RevieraCanvas, Size RevieraSize) {
    final double RevieraWidth = RevieraSize.width;
    final double RevieraHeight = RevieraSize.height;

    final Paint RevieraBackgroundPaint = Paint()
      ..color = const Color(0xFF05071B)
      ..style = PaintingStyle.fill;
    RevieraCanvas.drawRect(Offset.zero & RevieraSize, RevieraBackgroundPaint);

    final double RevieraPulse = (RevieraMath.sin(RevieraPhase) + 1) / 2;

    final Paint RevieraCirclePaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = RadialGradient(
        colors: <Color>[
          Colors.red.withOpacity(0.14 + 0.16 * RevieraPulse),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(RevieraWidth * 0.5, RevieraHeight * 0.45),
          radius: RevieraHeight * (0.4 + 0.15 * RevieraPulse),
        ),
      );

    RevieraCanvas.drawCircle(
      Offset(RevieraWidth * 0.5, RevieraHeight * 0.45),
      RevieraHeight * (0.4 + 0.15 * RevieraPulse),
      RevieraCirclePaint,
    );

    final Paint RevieraOuterPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = RadialGradient(
        colors: <Color>[
          Colors.redAccent.withOpacity(0.10 + 0.10 * (1 - RevieraPulse)),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(RevieraWidth * 0.5, RevieraHeight * 0.45),
          radius: RevieraHeight * (0.55 + 0.10 * (1 - RevieraPulse)),
        ),
      );
    RevieraCanvas.drawCircle(
      Offset(RevieraWidth * 0.5, RevieraHeight * 0.45),
      RevieraHeight * (0.55 + 0.10 * (1 - RevieraPulse)),
      RevieraOuterPaint,
    );

    final double RevieraBaseSize = RevieraWidth * 0.35;
    final double RevieraFontSize =
        RevieraBaseSize + RevieraPulse * (RevieraBaseSize * 0.15);

    const String RevieraLetter = 'N';
    const String RevieraWord = 'CUP';

    final TextPainter RevieraLetterPainter = TextPainter(
      text: TextSpan(
        text: RevieraLetter,
        style: TextStyle(
          fontSize: RevieraFontSize,
          fontWeight: FontWeight.w900,
          color: Colors.red.shade600,
          letterSpacing: 4,
          shadows: <Shadow>[
            Shadow(
              color: Colors.redAccent.withOpacity(0.8),
              blurRadius: 22 + 18 * RevieraPulse,
              offset: const Offset(0, 0),
            ),
            Shadow(
              color: Colors.black.withOpacity(0.8),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: RevieraWidth);

    final double RevieraLetterX = (RevieraWidth - RevieraLetterPainter.width) / 2;
    final double RevieraLetterY = (RevieraHeight - RevieraLetterPainter.height) / 2;

    final Offset RevieraLetterOffset = Offset(RevieraLetterX, RevieraLetterY);

    final Rect RevieraLetterRect = Rect.fromCenter(
      center: Offset(RevieraWidth / 2, RevieraHeight / 2),
      width: RevieraLetterPainter.width * 1.4,
      height: RevieraLetterPainter.height * 1.6,
    );

    final Paint RevieraGlowPaint = Paint()
      ..maskFilter = MaskFilter.blur(
        BlurStyle.normal,
        28 + 24 * RevieraPulse,
      )
      ..color = Colors.red.withOpacity(0.7 + 0.2 * RevieraPulse);

    RevieraCanvas.saveLayer(RevieraLetterRect, RevieraGlowPaint);
    RevieraLetterPainter.paint(RevieraCanvas, RevieraLetterOffset);
    RevieraCanvas.restore();

    RevieraLetterPainter.paint(RevieraCanvas, RevieraLetterOffset);

    final double RevieraCupFontSize = RevieraWidth * 0.11;

    final TextPainter RevieraCupPainterReal = TextPainter(
      text: TextSpan(
        text: RevieraWord,
        style: TextStyle(
          fontSize: RevieraCupFontSize,
          fontWeight: FontWeight.w600,
          color: Colors.red.shade100.withOpacity(0.95),
          letterSpacing: 5,
          shadows: <Shadow>[
            Shadow(
              color: Colors.redAccent.withOpacity(0.7),
              blurRadius: 12 + 10 * RevieraPulse,
              offset: const Offset(0, 0),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: RevieraWidth);

    final double RevieraCupX = (RevieraWidth - RevieraCupPainterReal.width) / 2;
    final double RevieraCupY =
        RevieraLetterY + RevieraLetterPainter.height + RevieraHeight * 0.03;

    final Offset RevieraCupOffset = Offset(RevieraCupX, RevieraCupY);
    RevieraCupPainterReal.paint(RevieraCanvas, RevieraCupOffset);
  }

  @override
  bool shouldRepaint(covariant RevieraLoaderPainter RevieraOldDelegate) =>
      RevieraOldDelegate.RevieraPhase != RevieraPhase;
}

// ============================================================================
// Статистика (RevieraFinalUrl / RevieraPostStat)
// ============================================================================

Future<String> RevieraFinalUrl(
    String RevieraStartUrl, {
      int RevieraMaxHops = 10,
    }) async {
  final HttpClient RevieraClient = HttpClient();

  try {
    Uri RevieraCurrentUri = Uri.parse(RevieraStartUrl);

    for (int RevieraI = 0; RevieraI < RevieraMaxHops; RevieraI++) {
      final HttpClientRequest RevieraRequest =
      await RevieraClient.getUrl(RevieraCurrentUri);
      RevieraRequest.followRedirects = false;
      final HttpClientResponse RevieraResponse = await RevieraRequest.close();

      if (RevieraResponse.isRedirect) {
        final String? RevieraLoc =
        RevieraResponse.headers.value(HttpHeaders.locationHeader);
        if (RevieraLoc == null || RevieraLoc.isEmpty) break;

        final Uri RevieraNextUri = Uri.parse(RevieraLoc);
        RevieraCurrentUri = RevieraNextUri.hasScheme
            ? RevieraNextUri
            : RevieraCurrentUri.resolveUri(RevieraNextUri);
        continue;
      }

      return RevieraCurrentUri.toString();
    }

    return RevieraCurrentUri.toString();
  } catch (RevieraError) {
    debugPrint('revieraFinalUrl error: $RevieraError');
    return RevieraStartUrl;
  } finally {
    RevieraClient.close(force: true);
  }
}

Future<void> RevieraPostStat({
  required String RevieraEvent,
  required int RevieraTimeStart,
  required String RevieraUrl,
  required int RevieraTimeFinish,
  required String RevieraAppSid,
  int? RevieraFirstPageTs,
}) async {
  try {
    final String RevieraResolvedUrl = await RevieraFinalUrl(RevieraUrl);
    final Map<String, dynamic> RevieraPayload = <String, dynamic>{
      'event': RevieraEvent,
      'timestart': RevieraTimeStart,
      'timefinsh': RevieraTimeFinish,
      'url': RevieraResolvedUrl,
      'appleID': '6755681349',
      'open_count': '$RevieraAppSid/$RevieraTimeStart',
    };

    debugPrint('revieraPostStat $RevieraPayload');

    final http.Response RevieraResp = await http.post(
      Uri.parse('$RevieraStatEndpoint/$RevieraAppSid'),
      headers: <String, String>{
        'Content-Type': 'application/json',
      },
      body: jsonEncode(RevieraPayload),
    );

    debugPrint('revieraPostStat resp=${RevieraResp.statusCode} body=${RevieraResp.body}');
  } catch (RevieraError) {
    debugPrint('revieraPostStat error: $RevieraError');
  }
}

// ============================================================================
// WebView-экран: RevieraTableView
// ============================================================================

class RevieraTableView extends StatefulWidget with WidgetsBindingObserver {
  String RevieraStartingUrl;
  RevieraTableView(this.RevieraStartingUrl, {super.key});

  @override
  State<RevieraTableView> createState() => _RevieraTableViewState(RevieraStartingUrl);
}

class _RevieraTableViewState extends State<RevieraTableView>
    with WidgetsBindingObserver {
  _RevieraTableViewState(this.RevieraCurrentUrl);

  final RevieraVault RevieraVaultInstance = RevieraVault();

  late InAppWebViewController RevieraWebViewController;
  String? RevieraPushToken;
  final RevieraDeviceProfile RevieraDeviceProfileInstance = RevieraDeviceProfile();
  final RevieraSpy RevieraSpyInstance = RevieraSpy();

  bool RevieraOverlayBusy = false;
  String RevieraCurrentUrl;
  DateTime? RevieraLastPausedAt;

  bool RevieraLoadedOnceSent = false;
  int? RevieraFirstPageTimestamp;
  int RevieraStartLoadTimestamp = 0;

  // --------- Социальные / внешние хосты / схемы ---------

  final Set<String> RevieraExternalHosts = <String>{
    't.me',
    'telegram.me',
    'telegram.dog',
    'wa.me',
    'api.whatsapp.com',
    'chat.whatsapp.com',
    'bnl.com',
    'www.bnl.com',
    'facebook.com',
    'www.facebook.com',
    'm.facebook.com',
    'instagram.com',
    'www.instagram.com',
    'twitter.com',
    'www.twitter.com',
    'x.com',
    'www.x.com',
  };

  final Set<String> RevieraExternalSchemes = <String>{
    'tg',
    'telegram',
    'whatsapp',
    'bnl',
    'fb-messenger',
    'sgnl',
    'tel',
    'mailto',
  };

  final Set<String> RevieraSpecialSchemes = <String>{
    'tg',
    'telegram',
    'whatsapp',
    'viber',
    'skype',
    'fb-messenger',
    'sgnl',
    'tel',
    'mailto',
    'bnl',
  };

  // --------- UserAgent + SafeArea ---------

  String? _baseUserAgent;
  String _currentUserAgent = '';
  String? _serverUserAgent;
  bool _isInGoogleAuth = false;

  bool _safeAreaEnabled = false;
  Color _safeAreaBackgroundColor = Colors.black;

  // --------- POPUP (window.open) ---------

  InAppWebViewController? _popupWebViewController;
  bool _isPopupVisible = false;
  String? _popupUrl;
  CreateWindowAction? _popupCreateAction;
  bool _popupCanGoBack = false;
  String? _popupCurrentUrl;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    FirebaseMessaging.onBackgroundMessage(RevieraFcmBackgroundHandler);

    RevieraFirstPageTimestamp = DateTime.now().millisecondsSinceEpoch;

    _loadSafeAreaFromPrefs();

    RevieraInitPushAndGetToken();

    RevieraDeviceProfileInstance.RevieraInitialize().then((_) async {
      if (!mounted) return;
      await _updateLocalStorage();
    });

    RevieraWireForegroundPushHandlers();
    RevieraBindPlatformNotificationTap();
    RevieraSpyInstance.RevieraStart(RevieraOnUpdate: () {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState RevieraState) {
    if (RevieraState == AppLifecycleState.paused) {
      RevieraLastPausedAt = DateTime.now();
    }
    if (RevieraState == AppLifecycleState.resumed) {
      if (Platform.isIOS && RevieraLastPausedAt != null) {
        final DateTime RevieraNow = DateTime.now();
        final Duration RevieraDrift = RevieraNow.difference(RevieraLastPausedAt!);
        if (RevieraDrift > const Duration(minutes: 25)) {
          RevieraForceReloadToLobby();
        }
      }
      RevieraLastPausedAt = null;
    }
  }

  void RevieraForceReloadToLobby() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((Duration RevieraDuration) {
      if (!mounted) return;
    });
  }

  // --------------------------------------------------------------------------
  // Push / FCM
  // --------------------------------------------------------------------------

  void RevieraWireForegroundPushHandlers() {
    FirebaseMessaging.onMessage.listen((RemoteMessage RevieraMsg) {
      if (RevieraMsg.data['uri'] != null) {
        RevieraNavigateTo(RevieraMsg.data['uri'].toString());
      } else {
        RevieraReturnToCurrentUrl();
      }
    });

    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage RevieraMsg) {
      if (RevieraMsg.data['uri'] != null) {
        RevieraNavigateTo(RevieraMsg.data['uri'].toString());
      } else {
        RevieraReturnToCurrentUrl();
      }
    });
  }

  void RevieraNavigateTo(String RevieraNewUrl) async {
    await RevieraWebViewController.loadUrl(
      urlRequest: URLRequest(url: WebUri(RevieraNewUrl)),
    );
  }

  void RevieraReturnToCurrentUrl() async {
    Future<void>.delayed(const Duration(seconds: 3), () {
      RevieraWebViewController.loadUrl(
        urlRequest: URLRequest(url: WebUri(RevieraCurrentUrl)),
      );
    });
  }

  Future<void> RevieraInitPushAndGetToken() async {
    final FirebaseMessaging RevieraFm = FirebaseMessaging.instance;
    await RevieraFm.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    RevieraPushToken = await RevieraFm.getToken();
  }

  // --------------------------------------------------------------------------
  // Привязка канала: тап по уведомлению из native
  // --------------------------------------------------------------------------

  void RevieraBindPlatformNotificationTap() {
    MethodChannel('com.example.fcm/notification')
        .setMethodCallHandler((MethodCall RevieraCall) async {
      if (RevieraCall.method == "onNotificationTap") {
        final Map<String, dynamic> RevieraPayload =
        Map<String, dynamic>.from(RevieraCall.arguments);
        debugPrint("URI from platform tap: ${RevieraPayload['uri']}");
        final String? RevieraUriString = RevieraPayload["uri"]?.toString();
        if (RevieraUriString != null && !RevieraUriString.contains("Нет URI")) {
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute<Widget>(
              builder: (BuildContext RevieraContext) =>
                  RevieraTableView(RevieraUriString),
            ),
                (Route<dynamic> RevieraRoute) => false,
          );
        }
      }
    });
  }

  // --------------------------------------------------------------------------
  // localStorage + SharedPreferences: профиль устройства
  // --------------------------------------------------------------------------

  Future<void> _updateLocalStorage() async {
    try {
      final Map<String, dynamic> data =
      RevieraDeviceProfileInstance.RevieraAsMap(RevieraFcmToken: RevieraPushToken);

      final String json = jsonEncode(data);

      await RevieraWebViewController.evaluateJavascript(
        source: "localStorage.setItem('app_data', JSON.stringify($json));",
      );

      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setString('app_data', json);

      RevieraVaultInstance.RevieraLoggerInstance
          .RevieraLogInfo('app_data saved to localStorage & SharedPreferences: $json');
    } catch (e, st) {
      RevieraVaultInstance.RevieraLoggerInstance
          .RevieraLogError('updateLocalStorage error: $e\n$st');
    }
  }

  Future<void> _restoreAppDataFromPrefsToLocalStorage() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final String? savedJson = prefs.getString('app_data');
      if (savedJson == null || savedJson.isEmpty) {
        return;
      }

      final String js =
          "localStorage.setItem('app_data', JSON.stringify($savedJson));";

      await RevieraWebViewController.evaluateJavascript(source: js);

      RevieraVaultInstance.RevieraLoggerInstance.RevieraLogInfo(
          'app_data restored from SharedPreferences to localStorage: $savedJson');
    } catch (e, st) {
      RevieraVaultInstance.RevieraLoggerInstance.RevieraLogError(
          '_restoreAppDataFromPrefsToLocalStorage error: $e\n$st');
    }
  }

  // --------------------------------------------------------------------------
  // UserAgent / SafeArea helpers
  // --------------------------------------------------------------------------

  bool _isGoogleUrl(Uri uri) {
    final String full = uri.toString().toLowerCase();
    return full.contains('google');
  }

  Future<void> _applyUserAgent({String? fullua, String? uatail}) async {
    if (_baseUserAgent == null || _baseUserAgent!.trim().isEmpty) {
      try {
        final ua = await RevieraWebViewController.evaluateJavascript(
          source: "navigator.userAgent",
        );
        if (ua is String && ua.trim().isNotEmpty) {
          _baseUserAgent = ua.trim();
          _currentUserAgent = _baseUserAgent!;
          RevieraDeviceProfileInstance.RevieraBaseUserAgent = _baseUserAgent;
          RevieraVaultInstance.RevieraLoggerInstance
              .RevieraLogInfo('Base User-Agent detected: $_baseUserAgent');
        }
      } catch (e) {
        RevieraVaultInstance.RevieraLoggerInstance
            .RevieraLogWarn('Failed to get base userAgent from JS: $e');
      }
    }

    if (_baseUserAgent == null || _baseUserAgent!.trim().isEmpty) {
      RevieraVaultInstance.RevieraLoggerInstance
          .RevieraLogWarn('Base User-Agent is null, skip UA update');
      return;
    }

    String newUa;
    if (fullua != null && fullua.trim().isNotEmpty) {
      newUa = fullua.trim();
    } else if (uatail != null && uatail.trim().isNotEmpty) {
      newUa = "${_baseUserAgent!}/${uatail.trim()}";
    } else {
      newUa = _baseUserAgent!;
    }

    _serverUserAgent = newUa;
    RevieraVaultInstance.RevieraLoggerInstance
        .RevieraLogInfo('Server UA calculated: $_serverUserAgent');
  }

  Future<void> _updateUserAgentFromServerPayload(
      Map<dynamic, dynamic> root) async {
    String? fullua;
    String? uatail;

    final dynamic content = root['content'];
    if (content is Map) {
      if (content['fullua'] != null &&
          content['fullua'].toString().trim().isNotEmpty) {
        fullua = content['fullua'].toString().trim();
      }
      if (content['uatail'] != null &&
          content['uatail'].toString().trim().isNotEmpty) {
        uatail = content['uatail'].toString().trim();
      }
    }

    if (fullua == null &&
        root['fullua'] != null &&
        root['fullua'].toString().trim().isNotEmpty) {
      fullua = root['fullua'].toString().trim();
    }
    if (uatail == null &&
        root['uatail'] != null &&
        root['uatail'].toString().trim().isNotEmpty) {
      uatail = root['uatail'].toString().trim();
    }

    if (uatail == null) {
      final dynamic adata = root['adata'];
      if (adata is Map &&
          adata['uatail'] != null &&
          adata['uatail'].toString().trim().isNotEmpty) {
        uatail = adata['uatail'].toString().trim();
      }
    }

    await _applyUserAgent(fullua: fullua, uatail: uatail);
  }

  Future<void> _applyNormalUserAgentIfNeeded() async {
    if (_isInGoogleAuth) {
      RevieraVaultInstance.RevieraLoggerInstance.RevieraLogInfo(
          'Skip normal UA apply because we are in Google auth');
      return;
    }

    final String targetUa = _serverUserAgent ?? _baseUserAgent ?? 'random';

    if (targetUa == _currentUserAgent) return;

    try {
      await RevieraWebViewController.setSettings(
        settings: InAppWebViewSettings(userAgent: targetUa),
      );
      _currentUserAgent = targetUa;
      debugPrint('[UA] NORMAL WEBVIEW USER AGENT: $_currentUserAgent');
    } catch (e) {
      RevieraVaultInstance.RevieraLoggerInstance
          .RevieraLogError('Error while setting UA "$targetUa": $e');
    }
  }

  Future<void> _addRandomToUserAgentForGoogle() async {
    const String targetUa = 'random';
    if (_currentUserAgent == targetUa && _isInGoogleAuth) return;

    try {
      await RevieraWebViewController.setSettings(
        settings: InAppWebViewSettings(userAgent: targetUa),
      );
      _currentUserAgent = targetUa;
      _isInGoogleAuth = true;
      debugPrint('[UA] GOOGLE RANDOM USER AGENT: $_currentUserAgent');
    } catch (e) {
      RevieraVaultInstance.RevieraLoggerInstance
          .RevieraLogError('Error setting RANDOM UA for Google: $e');
    }
  }

  Future<void> _restoreUserAgentAfterGoogleIfNeeded() async {
    if (!_isInGoogleAuth) return;
    _isInGoogleAuth = false;
    await _applyNormalUserAgentIfNeeded();
  }

  Color _parseHexColor(String hex, {Color fallback = const Color(0xFF1A1A22)}) {
    String value = hex.trim();
    if (value.startsWith('#')) value = value.substring(1);
    if (value.length == 6) value = 'FF$value';
    final intColor = int.tryParse(value, radix: 16);
    if (intColor == null) return fallback;
    return Color(intColor);
  }

  Future<void> _loadSafeAreaFromPrefs() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      final bool enabled = prefs.getBool(RevieraSafeAreaEnabledKey) ?? false;
      final String colorHex = prefs.getString(RevieraSafeAreaColorKey) ?? '';

      Color bg = Colors.black;
      if (enabled) {
        if (colorHex.isNotEmpty) {
          bg = _parseHexColor(colorHex, fallback: const Color(0xFF1A1A22));
        } else {
          bg = const Color(0xFF1A1A22);
        }
      }

      if (!mounted) return;

      setState(() {
        _safeAreaEnabled = enabled;
        _safeAreaBackgroundColor = bg;
        RevieraDeviceProfileInstance.RevieraSafeAreaEnabled = enabled;
        RevieraDeviceProfileInstance.RevieraSafeAreaColor =
        enabled ? (colorHex.isNotEmpty ? colorHex : '#1A1A22') : '';
      });

      RevieraVaultInstance.RevieraLoggerInstance.RevieraLogInfo(
          'SafeArea loaded from prefs: enabled=$enabled, color="$colorHex"');
    } catch (e, st) {
      RevieraVaultInstance.RevieraLoggerInstance
          .RevieraLogError('_loadSafeAreaFromPrefs error: $e\n$st');
    }
  }

  void _updateSafeAreaFromServerPayload(Map<dynamic, dynamic> root) {
    bool? safearea;
    String? bgLightHex;
    String? bgDarkHex;

    final dynamic content = root['content'];
    if (content is Map) {
      if (content['safearea'] != null) {
        final dynamic raw = content['safearea'];
        if (raw is bool) {
          safearea = raw;
        } else if (raw is String) {
          final String v = raw.toLowerCase().trim();
          if (v == 'true' || v == '1' || v == 'yes') safearea = true;
          if (v == 'false' || v == '0' || v == 'no') safearea = false;
        } else if (raw is num) {
          safearea = raw != 0;
        }
      }

      if (content['safearea_color'] != null &&
          content['safearea_color'].toString().trim().isNotEmpty) {
        bgLightHex = content['safearea_color'].toString().trim();
        bgDarkHex = bgLightHex;
      }
    }

    final dynamic adata = root['adata'];
    if (adata is Map) {
      if (safearea == null && adata['safearea'] != null) {
        final dynamic raw = adata['safearea'];
        if (raw is bool) {
          safearea = raw;
        } else if (raw is String) {
          final String v = raw.toLowerCase().trim();
          if (v == 'true' || v == '1' || v == 'yes') safearea = true;
          if (v == 'false' || v == '0' || v == 'no') safearea = false;
        } else if (raw is num) {
          safearea = raw != 0;
        }
      }

      if (adata['bgsareaw'] != null &&
          adata['bgsareaw'].toString().trim().isNotEmpty) {
        bgLightHex = adata['bgsareaw'].toString().trim();
      }
      if (adata['bgsareab'] != null &&
          adata['bgsareab'].toString().trim().isNotEmpty) {
        bgDarkHex = adata['bgsareab'].toString().trim();
      }
    }

    if (safearea == null && root['safearea'] != null) {
      final dynamic raw = root['safearea'];
      if (raw is bool) {
        safearea = raw;
      } else if (raw is String) {
        final String v = raw.toLowerCase().trim();
        if (v == 'true' || v == '1' || v == 'yes') safearea = true;
        if (v == 'false' || v == '0' || v == 'no') safearea = false;
      } else if (raw is num) {
        safearea = raw != 0;
      }
    }

    if (safearea == null) return;

    final Brightness platformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;

    String? chosenHex;
    if (platformBrightness == Brightness.light) {
      chosenHex = bgLightHex ?? bgDarkHex;
    } else {
      chosenHex = bgDarkHex ?? bgLightHex;
    }

    Color background = safearea ? const Color(0xFF1A1A22) : Colors.black;

    if (safearea && chosenHex != null && chosenHex.isNotEmpty) {
      background = _parseHexColor(chosenHex, fallback: const Color(0xFF1A1A22));
    }

    setState(() {
      _safeAreaEnabled = safearea!;
      _safeAreaBackgroundColor = background;
      RevieraDeviceProfileInstance.RevieraSafeAreaEnabled = safearea;
      RevieraDeviceProfileInstance.RevieraSafeAreaColor =
      safearea ? (chosenHex ?? '#1A1A22') : '';
    });

    () async {
      try {
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        await prefs.setBool(RevieraSafeAreaEnabledKey, safearea!);
        await prefs.setString(
          RevieraSafeAreaColorKey,
          RevieraDeviceProfileInstance.RevieraSafeAreaColor ?? '',
        );
        RevieraVaultInstance.RevieraLoggerInstance.RevieraLogInfo(
          'SafeArea saved to prefs: enabled=$safearea, color="${RevieraDeviceProfileInstance.RevieraSafeAreaColor}"',
        );
      } catch (e, st) {
        RevieraVaultInstance.RevieraLoggerInstance
            .RevieraLogError('Error saving SafeArea to prefs: $e\n$st');
      }
    }();
  }

  // --------------------------------------------------------------------------
  // POPUP helpers
  // --------------------------------------------------------------------------

  InAppWebViewSettings _popupSettings() {
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      disableDefaultErrorPage: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      allowsPictureInPictureMediaPlayback: true,
      useOnDownloadStart: true,
      javaScriptCanOpenWindowsAutomatically: true,
      useShouldOverrideUrlLoading: true,
      supportMultipleWindows: true,
      transparentBackground: false,
      thirdPartyCookiesEnabled: true,
      sharedCookiesEnabled: true,
      domStorageEnabled: true,
      databaseEnabled: true,
      cacheEnabled: true,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
      allowsBackForwardNavigationGestures: true,
    );
  }

  void _openPopup(CreateWindowAction req, {String? urlString}) {
    setState(() {
      _popupCreateAction = req;
      _popupUrl = (urlString != null && urlString.isNotEmpty)
          ? urlString
          : req.request.url?.toString();
      _popupCurrentUrl = _popupUrl;
      _isPopupVisible = true;
      _popupCanGoBack = false;
    });
  }

  void _closePopup() {
    setState(() {
      _isPopupVisible = false;
      _popupUrl = null;
      _popupCurrentUrl = null;
      _popupCreateAction = null;
      _popupCanGoBack = false;
      _popupWebViewController = null;
    });
  }

  Future<void> _refreshPopupCanGoBack() async {
    final InAppWebViewController? c = _popupWebViewController;
    if (c == null) {
      if (_popupCanGoBack && mounted) {
        setState(() {
          _popupCanGoBack = false;
        });
      }
      return;
    }
    try {
      final bool can = await c.canGoBack();
      if (!mounted) return;
      if (can != _popupCanGoBack) {
        setState(() {
          _popupCanGoBack = can;
        });
      }
    } catch (_) {}
  }

  Future<void> _handlePopupBackPressed() async {
    final InAppWebViewController? c = _popupWebViewController;
    if (c == null) {
      _closePopup();
      return;
    }
    try {
      if (await c.canGoBack()) {
        await c.goBack();
        Future<void>.delayed(const Duration(milliseconds: 200), () {
          _refreshPopupCanGoBack();
        });
      } else {
        _closePopup();
      }
    } catch (_) {
      _closePopup();
    }
  }

  Widget _buildPopupOverlay() {
    if (!_isPopupVisible || (_popupUrl == null && _popupCreateAction == null)) {
      return const SizedBox.shrink();
    }

    return Positioned.fill(
      child: Container(
        color: Colors.black.withOpacity(0.96),
        child: Column(
          children: [
            SafeArea(
              bottom: false,
              child: Container(
                color: Colors.black,
                height: 48,
                child: Row(
                  children: [
                    if (_popupCanGoBack)
                      IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: _handlePopupBackPressed,
                      )
                    else
                      IconButton(
                        icon: const Icon(Icons.close, color: Colors.white),
                        onPressed: _closePopup,
                      ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
            const Divider(height: 1, color: Colors.white24),
            Expanded(
              child: InAppWebView(
                windowId: _popupCreateAction?.windowId,
                initialUrlRequest:
                (_popupCreateAction?.windowId == null && _popupUrl != null)
                    ? URLRequest(url: WebUri(_popupUrl!))
                    : null,
                initialSettings: _popupSettings(),
                onWebViewCreated: (InAppWebViewController controller) async {
                  _popupWebViewController = controller;
                },
                onLoadStart: (controller, uri) async {
                  if (uri != null) {
                    setState(() {
                      _popupCurrentUrl = uri.toString();
                    });
                  }
                  await _refreshPopupCanGoBack();
                },
                onPermissionRequest: (controller, request) async {
                  return PermissionResponse(
                    resources: request.resources,
                    action: PermissionResponseAction.GRANT,
                  );
                },
                onLoadStop: (controller, uri) async {
                  if (uri != null) {
                    setState(() {
                      _popupCurrentUrl = uri.toString();
                    });
                  }
                  await _refreshPopupCanGoBack();
                },
                onUpdateVisitedHistory:
                    (controller, url, isReload) async {
                  if (url != null) {
                    setState(() {
                      _popupCurrentUrl = url.toString();
                    });
                  }
                  await _refreshPopupCanGoBack();
                },
                shouldOverrideUrlLoading: (
                    InAppWebViewController controller,
                    NavigationAction RevieraNav,
                    ) async {
                  final Uri? uri = RevieraNav.request.url;
                  if (uri == null) {
                    return NavigationActionPolicy.ALLOW;
                  }

                  final String scheme = uri.scheme.toLowerCase();

                  if (RevieraKit.RevieraLooksLikeBareMail(uri)) {
                    final Uri mailto = RevieraKit.RevieraToMailto(uri);
                    await RevieraLinker.RevieraOpen(RevieraKit.RevieraGmailize(mailto));
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme == 'mailto') {
                    await RevieraLinker.RevieraOpen(RevieraKit.RevieraGmailize(uri));
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme == 'tel') {
                    await launchUrl(
                      uri,
                      mode: LaunchMode.externalApplication,
                    );
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (RevieraIsBankScheme(uri) ||
                      ((scheme == 'http' || scheme == 'https') &&
                          RevieraIsBankDomain(uri))) {
                    await RevieraOpenBank(uri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme != 'http' && scheme != 'https') {
                    return NavigationActionPolicy.CANCEL;
                  }

                  return NavigationActionPolicy.ALLOW;
                },
                onCloseWindow: (controller) {
                  _closePopup();
                },
                onDownloadStartRequest: (controller, req) async {
                  await RevieraLinker.RevieraOpen(req.url);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // UI
  // --------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    RevieraBindPlatformNotificationTap();

    final bool RevieraIsDark =
        MediaQuery.of(context).platformBrightness == Brightness.dark;

    final Color bgColor = _safeAreaEnabled
        ? _safeAreaBackgroundColor
        : (RevieraIsDark ? Colors.black : Colors.white);

    final Widget webView = InAppWebView(
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        disableDefaultErrorPage: true,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        allowsPictureInPictureMediaPlayback: true,
        useOnDownloadStart: true,
        javaScriptCanOpenWindowsAutomatically: true,
        useShouldOverrideUrlLoading: true,
        supportMultipleWindows: true,
      ),
      initialUrlRequest: URLRequest(
        url: WebUri(RevieraCurrentUrl),
      ),
      onWebViewCreated: (InAppWebViewController RevieraController) async {
        RevieraWebViewController = RevieraController;

        try {
          final ua = await RevieraController.evaluateJavascript(
            source: "navigator.userAgent",
          );
          if (ua is String && ua.trim().isNotEmpty) {
            _baseUserAgent = ua.trim();
            _currentUserAgent = _baseUserAgent!;
            RevieraDeviceProfileInstance.RevieraBaseUserAgent = _baseUserAgent;
            debugPrint('[UA] INITIAL: $_baseUserAgent');
          }
        } catch (e) {
          RevieraVaultInstance.RevieraLoggerInstance
              .RevieraLogWarn('Failed to read navigator.userAgent: $e');
        }

        await _applyNormalUserAgentIfNeeded();

        await _updateLocalStorage();

        Future<void>.delayed(const Duration(seconds: 6), () async {
          if (!mounted) return;
          await _restoreAppDataFromPrefsToLocalStorage();
        });

        RevieraWebViewController.addJavaScriptHandler(
          handlerName: 'onServerResponse',
          callback: (List<dynamic> RevieraArgs) {
            RevieraVaultInstance.RevieraLoggerInstance
                .RevieraLogInfo("JS Args: $RevieraArgs");

            try {
              dynamic first = RevieraArgs.isNotEmpty ? RevieraArgs[0] : null;

              if (first is List && first.isNotEmpty) {
                first = first.first;
              }

              if (first is Map) {
                final Map<dynamic, dynamic> root = first;

                _updateSafeAreaFromServerPayload(root);
                _updateUserAgentFromServerPayload(root);
                _applyNormalUserAgentIfNeeded();

                _updateLocalStorage();
              }

              try {
                return RevieraArgs
                    .reduce((dynamic RevieraV, dynamic RevieraE) => RevieraV + RevieraE);
              } catch (_) {
                return RevieraArgs.toString();
              }
            } catch (e) {
              return RevieraArgs.toString();
            }
          },
        );
      },
      onLoadStart: (
          InAppWebViewController RevieraController,
          Uri? RevieraUri,
          ) async {
        RevieraStartLoadTimestamp = DateTime.now().millisecondsSinceEpoch;

        if (RevieraUri != null) {
          if (_isGoogleUrl(RevieraUri)) {
            await _addRandomToUserAgentForGoogle();
          } else {
            await _restoreUserAgentAfterGoogleIfNeeded();
            await _applyNormalUserAgentIfNeeded();
          }

          if (RevieraKit.RevieraLooksLikeBareMail(RevieraUri)) {
            try {
              await RevieraController.stopLoading();
            } catch (_) {}
            final Uri RevieraMailto = RevieraKit.RevieraToMailto(RevieraUri);
            await RevieraLinker.RevieraOpen(
              RevieraKit.RevieraGmailize(RevieraMailto),
            );
            return;
          }

          if (RevieraIsBankScheme(RevieraUri) ||
              ((RevieraUri.scheme == 'http' || RevieraUri.scheme == 'https') &&
                  RevieraIsBankDomain(RevieraUri))) {
            try {
              await RevieraController.stopLoading();
            } catch (_) {}
            await RevieraOpenBank(RevieraUri);
            return;
          }

          final String RevieraScheme = RevieraUri.scheme.toLowerCase();
          if (RevieraScheme != 'http' && RevieraScheme != 'https') {
            try {
              await RevieraController.stopLoading();
            } catch (_) {}
          }
        }
      },
      onLoadStop: (
          InAppWebViewController RevieraController,
          Uri? RevieraUri,
          ) async {
        await RevieraController.evaluateJavascript(
          source: "console.log('Hello from Roulette JS!');",
        );

        setState(() {
          RevieraCurrentUrl = RevieraUri?.toString() ?? RevieraCurrentUrl;
        });

        await _restoreUserAgentAfterGoogleIfNeeded();
        await _applyNormalUserAgentIfNeeded();

        await _updateLocalStorage();

        await _restoreAppDataFromPrefsToLocalStorage();

        Future<void>.delayed(const Duration(seconds: 20), () {
          RevieraSendLoadedOnce();
        });
      },
      shouldOverrideUrlLoading: (
          InAppWebViewController RevieraController,
          NavigationAction RevieraNav,
          ) async {
        final Uri? RevieraUri = RevieraNav.request.url;
        if (RevieraUri == null) {
          return NavigationActionPolicy.ALLOW;
        }

        if (_isGoogleUrl(RevieraUri)) {
          await _addRandomToUserAgentForGoogle();
        } else {
          await _restoreUserAgentAfterGoogleIfNeeded();
          await _applyNormalUserAgentIfNeeded();
        }

        if (RevieraKit.RevieraLooksLikeBareMail(RevieraUri)) {
          final Uri RevieraMailto = RevieraKit.RevieraToMailto(RevieraUri);
          await RevieraLinker.RevieraOpen(
            RevieraKit.RevieraGmailize(RevieraMailto),
          );
          return NavigationActionPolicy.CANCEL;
        }

        final String RevieraScheme = RevieraUri.scheme.toLowerCase();

        if (RevieraScheme == 'mailto') {
          await RevieraLinker.RevieraOpen(
            RevieraKit.RevieraGmailize(RevieraUri),
          );
          return NavigationActionPolicy.CANCEL;
        }

        if (RevieraIsBankScheme(RevieraUri) ||
            ((RevieraScheme == 'http' || RevieraScheme == 'https') &&
                RevieraIsBankDomain(RevieraUri))) {
          await RevieraOpenBank(RevieraUri);
          return NavigationActionPolicy.CANCEL;
        }

        if (RevieraScheme == 'tel') {
          await launchUrl(
            RevieraUri,
            mode: LaunchMode.externalApplication,
          );
          return NavigationActionPolicy.CANCEL;
        }

        final String RevieraHost = RevieraUri.host.toLowerCase();
        final bool RevieraIsSocial = RevieraHost.endsWith('facebook.com') ||
            RevieraHost.endsWith('instagram.com') ||
            RevieraHost.endsWith('twitter.com') ||
            RevieraHost.endsWith('x.com');

        if (RevieraIsSocial) {
          await RevieraLinker.RevieraOpen(RevieraUri);
          return NavigationActionPolicy.CANCEL;
        }

        if (RevieraIsExternalDestination(RevieraUri)) {
          final Uri RevieraMapped = RevieraMapExternalToHttp(RevieraUri);
          await RevieraLinker.RevieraOpen(RevieraMapped);
          return NavigationActionPolicy.CANCEL;
        }

        if (RevieraScheme != 'http' && RevieraScheme != 'https') {
          return NavigationActionPolicy.CANCEL;
        }

        return NavigationActionPolicy.ALLOW;
      },
      onCreateWindow: (
          InAppWebViewController RevieraController,
          CreateWindowAction RevieraReq,
          ) async {
        final Uri? RevieraUrl = RevieraReq.request.url;
        if (RevieraUrl == null) return false;

        if (_isGoogleUrl(RevieraUrl)) {
          await _addRandomToUserAgentForGoogle();
        } else {
          await _restoreUserAgentAfterGoogleIfNeeded();
          await _applyNormalUserAgentIfNeeded();
        }

        if (RevieraKit.RevieraLooksLikeBareMail(RevieraUrl)) {
          final Uri RevieraMail = RevieraKit.RevieraToMailto(RevieraUrl);
          await RevieraLinker.RevieraOpen(
            RevieraKit.RevieraGmailize(RevieraMail),
          );
          return false;
        }

        final String RevieraScheme = RevieraUrl.scheme.toLowerCase();

        if (RevieraScheme == 'mailto') {
          await RevieraLinker.RevieraOpen(
            RevieraKit.RevieraGmailize(RevieraUrl),
          );
          return false;
        }

        if (RevieraIsBankScheme(RevieraUrl) ||
            ((RevieraScheme == 'http' || RevieraScheme == 'https') &&
                RevieraIsBankDomain(RevieraUrl))) {
          await RevieraOpenBank(RevieraUrl);
          return false;
        }

        if (RevieraScheme == 'tel') {
          await launchUrl(
            RevieraUrl,
            mode: LaunchMode.externalApplication,
          );
          return false;
        }

        final String RevieraHost = RevieraUrl.host.toLowerCase();
        final bool RevieraIsSocial = RevieraHost.endsWith('facebook.com') ||
            RevieraHost.endsWith('instagram.com') ||
            RevieraHost.endsWith('twitter.com') ||
            RevieraHost.endsWith('x.com');

        if (RevieraIsSocial) {
          await RevieraLinker.RevieraOpen(RevieraUrl);
          return false;
        }

        if (RevieraIsExternalDestination(RevieraUrl)) {
          final Uri RevieraMapped = RevieraMapExternalToHttp(RevieraUrl);
          await RevieraLinker.RevieraOpen(RevieraMapped);
          return false;
        }

        if (RevieraScheme == 'http' || RevieraScheme == 'https') {
          _openPopup(RevieraReq, urlString: RevieraUrl.toString());
          return true;
        }

        return false;
      },
    );

    final Widget body = Stack(
      children: <Widget>[
        webView,
        if (RevieraOverlayBusy)
          const Positioned.fill(
            child: ColoredBox(
              color: Colors.black87,
              child: Center(
                child: CircularProgressIndicator(),
              ),
            ),
          ),
        _buildPopupOverlay(),
      ],
    );

    final Widget wrapped = _safeAreaEnabled ? SafeArea(child: body) : body;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: bgColor,
        body: wrapped,
      ),
    );
  }

  // ========================================================================
  // Внешние "столы" (протоколы/мессенджеры/соцсети)
  // ========================================================================

  bool RevieraIsExternalDestination(Uri RevieraUri) {
    final String RevieraScheme = RevieraUri.scheme.toLowerCase();
    if (RevieraExternalSchemes.contains(RevieraScheme)) {
      return true;
    }

    if (RevieraScheme == 'http' || RevieraScheme == 'https') {
      final String RevieraHost = RevieraUri.host.toLowerCase();
      if (RevieraExternalHosts.contains(RevieraHost)) {
        return true;
      }
      if (RevieraHost.endsWith('t.me')) return true;
      if (RevieraHost.endsWith('wa.me')) return true;
      if (RevieraHost.endsWith('m.me')) return true;
      if (RevieraHost.endsWith('signal.me')) return true;
      if (RevieraHost.endsWith('facebook.com')) return true;
      if (RevieraHost.endsWith('instagram.com')) return true;
      if (RevieraHost.endsWith('twitter.com')) return true;
      if (RevieraHost.endsWith('x.com')) return true;
    }

    return false;
  }

  Uri RevieraMapExternalToHttp(Uri RevieraUri) {
    final String RevieraScheme = RevieraUri.scheme.toLowerCase();

    if (RevieraScheme == 'tg' || RevieraScheme == 'telegram') {
      final Map<String, String> RevieraQp = RevieraUri.queryParameters;
      final String? RevieraDomain = RevieraQp['domain'];
      if (RevieraDomain != null && RevieraDomain.isNotEmpty) {
        return Uri.https('t.me', '/$RevieraDomain', <String, String>{
          if (RevieraQp['start'] != null) 'start': RevieraQp['start']!,
        });
      }
      final String RevieraPath = RevieraUri.path.isNotEmpty ? RevieraUri.path : '';
      return Uri.https(
        't.me',
        '/$RevieraPath',
        RevieraUri.queryParameters.isEmpty ? null : RevieraUri.queryParameters,
      );
    }

    if (RevieraScheme == 'whatsapp') {
      final Map<String, String> RevieraQp = RevieraUri.queryParameters;
      final String? RevieraPhone = RevieraQp['phone'];
      final String? RevieraText = RevieraQp['text'];
      if (RevieraPhone != null && RevieraPhone.isNotEmpty) {
        return Uri.https(
          'wa.me',
          '/${RevieraKit.RevieraDigitsOnly(RevieraPhone)}',
          <String, String>{
            if (RevieraText != null && RevieraText.isNotEmpty) 'text': RevieraText,
          },
        );
      }
      return Uri.https(
        'wa.me',
        '/',
        <String, String>{
          if (RevieraText != null && RevieraText.isNotEmpty) 'text': RevieraText,
        },
      );
    }

    if (RevieraScheme == 'bnl') {
      final String RevieraNewPath = RevieraUri.path.isNotEmpty ? RevieraUri.path : '';
      return Uri.https(
        'bnl.com',
        '/$RevieraNewPath',
        RevieraUri.queryParameters.isEmpty ? null : RevieraUri.queryParameters,
      );
    }

    return RevieraUri;
  }

  Future<void> RevieraSendLoadedOnce() async {
    if (RevieraLoadedOnceSent) {
      debugPrint('Reviera Loaded already sent, skip');
      return;
    }

    final int RevieraNow = DateTime.now().millisecondsSinceEpoch;

    await RevieraPostStat(
      RevieraEvent: 'Loaded',
      RevieraTimeStart: RevieraStartLoadTimestamp,
      RevieraTimeFinish: RevieraNow,
      RevieraUrl: RevieraCurrentUrl,
      RevieraAppSid: RevieraSpyInstance.RevieraAppsFlyerUid,
      RevieraFirstPageTs: RevieraFirstPageTimestamp,
    );

    RevieraLoadedOnceSent = true;
  }
}