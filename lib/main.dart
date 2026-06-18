import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show Platform, HttpHeaders, HttpClient, HttpClientRequest, HttpClientResponse;

import 'package:appsflyer_sdk/appsflyer_sdk.dart' as appsflyer_core;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
    MethodChannel,
    SystemChrome,
    SystemUiOverlayStyle,
    MethodCall,
    VoidCallback;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:http/http.dart' as http;

import 'package:package_info_plus/package_info_plus.dart';
import 'package:revmerge/pushMERGE.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz_zone;

import 'loaderMERGE.dart';

// ============================================================================
// Константы
// ============================================================================

const String revieraLoadedOnceKey = 'loaded_once';
const String revieraStatEndpoint = 'https://apistor.revieramerge.best/stat';
const String revieraCachedFcmKey = 'cached_fcm';
const String revieraCachedDeepKey = 'cached_deep_push_uri';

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
// OneLink / AppsFlyer домены — НЕ открывать во внешнем браузере
// ============================================================================

const Set<String> kRevieraOneLinkDomains = {
  'onelink.me',
  'app.appsflyer.com',
  'appsflyer.com',
  'af-link.com',
};

/// Проверяет, является ли URL ссылкой OneLink / AppsFlyer
bool RevieraIsOneLinkUrl(Uri uri) {
  final String host = uri.host.toLowerCase();
  if (host.isEmpty) return false;

  for (final String domain in kRevieraOneLinkDomains) {
    final String d = domain.toLowerCase();
    if (host == d || host.endsWith('.$d')) {
      return true;
    }
  }
  return false;
}

// ============================================================================
// Лёгкие сервисы
// ============================================================================

class RevieraLoggerService {
  static final RevieraLoggerService SharedInstance =
  RevieraLoggerService._InternalConstructor();

  RevieraLoggerService._InternalConstructor();

  factory RevieraLoggerService() => SharedInstance;

  final Connectivity RevieraConnectivity = Connectivity();

  void RevieraLogInfo(Object message) => print('[I] $message');
  void RevieraLogWarn(Object message) => print('[W] $message');
  void RevieraLogError(Object message) => print('[E] $message');
}

class RevieraNetworkService {
  final RevieraLoggerService RevieraLogger = RevieraLoggerService();

  Future<void> RevieraPostJson(
      String url,
      Map<String, dynamic> data,
      ) async {
    try {
      await http.post(
        Uri.parse(url),
        headers: <String, String>{'Content-Type': 'application/json'},
        body: jsonEncode(data),
      );
    } catch (error) {
      RevieraLogger.RevieraLogError('postJson error: $error');
    }
  }
}

// ============================================================================
// Утилита: одновременное сохранение JSON в localStorage и SharedPreferences
// ============================================================================

Future<void> RevieraSaveJsonToLocalStorageAndPrefs({
  required InAppWebViewController? controller,
  required String key,
  required Map<String, dynamic> data,
}) async {
  final String jsonString = jsonEncode(data);

  if (controller != null) {
    try {
      await controller.evaluateJavascript(
        source: "localStorage.setItem('$key', JSON.stringify($jsonString));",
      );
    } catch (e, st) {
      RevieraLoggerService().RevieraLogError(
          'RevieraSaveJsonToLocalStorageAndPrefs localStorage error: $e\n$st');
    }
  }

  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonString);
  } catch (e, st) {
    RevieraLoggerService().RevieraLogError(
        'RevieraSaveJsonToLocalStorageAndPrefs prefs error: $e\n$st');
  }
}

// ============================================================================
// Профиль устройства
// ============================================================================

class RevieraDeviceProfile {
  String? RevieraDeviceId;
  String? RevieraSessionId = '';
  String? RevieraPlatformName;
  String? RevieraOsVersion;
  String? RevieraAppVersion;
  String? RevieraLanguageCode;
  String? RevieraTimezoneName;
  bool RevieraPushEnabled = false;

  bool RevieraSafeAreaEnabled = false;
  String? RevieraSafeAreaColor;

  bool revieraCasher = false;

  String? RevieraBaseUserAgent;

  Map<String, dynamic>? RevieraLastPushData;

  Map<String, dynamic>? RevieraSavels;

  Future<void> RevieraInitialize() async {
    final DeviceInfoPlugin revieraDeviceInfoPlugin = DeviceInfoPlugin();

    if (Platform.isAndroid) {
      final AndroidDeviceInfo revieraAndroidInfo =
      await revieraDeviceInfoPlugin.androidInfo;
      RevieraDeviceId = revieraAndroidInfo.id;
      RevieraPlatformName = 'android';
      RevieraOsVersion = revieraAndroidInfo.version.release;
    } else if (Platform.isIOS) {
      final IosDeviceInfo revieraIosInfo = await revieraDeviceInfoPlugin.iosInfo;
      RevieraDeviceId = revieraIosInfo.identifierForVendor;
      RevieraPlatformName = 'ios';
      RevieraOsVersion = revieraIosInfo.systemVersion;
    }

    final PackageInfo revieraPackageInfo = await PackageInfo.fromPlatform();
    RevieraAppVersion = revieraPackageInfo.version;
    RevieraLanguageCode = Platform.localeName.split('_').first;
    RevieraTimezoneName = tz_zone.local.name;
    RevieraSessionId = 'test-${DateTime.now().millisecondsSinceEpoch}';
  }

  Map<String, dynamic> RevieraToMap({String? fcmToken}) => <String, dynamic>{
    'fcm_token': fcmToken ?? 'missing_token',
    'device_id': RevieraDeviceId ?? 'missing_id',
    'app_name': 'revieramerge',
    'instance_id': RevieraSessionId ?? 'missing_session',
    'platform': RevieraPlatformName ?? 'missing_system',
    'os_version': RevieraOsVersion ?? 'missing_build',
    'app_version': '1.4.1' ?? 'missing_app',
    'language': RevieraLanguageCode ?? 'en',
    'timezone': RevieraTimezoneName ?? 'UTC',
    'push_enabled': RevieraPushEnabled,
    'safe_area_native': RevieraSafeAreaEnabled,
    'useragent': RevieraBaseUserAgent ?? 'unknown_useragent',
    'savels': RevieraSavels ?? <String, dynamic>{},
    'fpscashier': revieraCasher,
  };
}

// ============================================================================
// AppsFlyer Spy
// ============================================================================

class RevieraAnalyticsSpyService {
  appsflyer_core.AppsFlyerOptions? RevieraAppsFlyerOptions;
  appsflyer_core.AppsflyerSdk? RevieraAppsFlyerSdk;

  String RevieraAppsFlyerUid = '';
  String RevieraAppsFlyerData = '';

  Map<String, dynamic>? RevieraAppsFlyerOneLinkData;

  void RevieraStartTracking({VoidCallback? onUpdate}) {
    final appsflyer_core.AppsFlyerOptions revieraConfig =
    appsflyer_core.AppsFlyerOptions(
      afDevKey: 'qsBLmy7dAXDQhowM8V3ca4',
      appId: '6781738249',
      showDebug: true,
      timeToWaitForATTUserAuthorization: 0,
    );

    RevieraAppsFlyerOptions = revieraConfig;
    RevieraAppsFlyerSdk = appsflyer_core.AppsflyerSdk(revieraConfig);

    RevieraAppsFlyerSdk?.initSdk(
      registerConversionDataCallback: true,
      registerOnAppOpenAttributionCallback: true,
      registerOnDeepLinkingCallback: true,
    );

    RevieraAppsFlyerSdk?.startSDK(
      onSuccess: () =>
          RevieraLoggerService().RevieraLogInfo('RevieraAnalyticsSpy started'),
      onError: (int code, String msg) => RevieraLoggerService()
          .RevieraLogError('RevieraAnalyticsSpy error $code: $msg'),
    );

    RevieraAppsFlyerSdk?.onInstallConversionData((dynamic value) {
      RevieraAppsFlyerData = value.toString();
      onUpdate?.call();
    });

    RevieraAppsFlyerSdk?.getAppsFlyerUID().then((dynamic value) {
      RevieraAppsFlyerUid = value.toString();
      onUpdate?.call();
    });
  }

  void RevieraSetOneLinkData(Map<String, dynamic> data) {
    RevieraAppsFlyerOneLinkData = data;
    RevieraLoggerService()
        .RevieraLogInfo('RevieraAnalyticsSpyService: OneLink data updated: $data');
  }
}

// ============================================================================
// FCM фон
// ============================================================================

@pragma('vm:entry-point')
Future<void> RevieraFcmBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();

  RevieraLoggerService().RevieraLogInfo('bg-fcm: ${message.messageId}');
  RevieraLoggerService().RevieraLogInfo('bg-data: ${message.data}');

  final dynamic revieraLink = message.data['uri'];
  if (revieraLink != null) {
    try {
      final SharedPreferences revieraPrefs = await SharedPreferences.getInstance();
      await revieraPrefs.setString(
        revieraCachedDeepKey,
        revieraLink.toString(),
      );
    } catch (e) {
      RevieraLoggerService().RevieraLogError('bg-fcm save deep failed: $e');
    }
  }
}

// ============================================================================
// FCM Bridge — токен
// ============================================================================

class RevieraFcmBridge {
  final RevieraLoggerService RevieraLogger = RevieraLoggerService();

  static const MethodChannel _tokenChannel =
  MethodChannel('com.example.fcm/token');

  String? RevieraToken;
  final List<void Function(String)> RevieraTokenWaiters =
  <void Function(String)>[];

  String? get RevieraFcmToken => RevieraToken;

  Timer? _requestTimer;
  int _requestAttempts = 0;
  final int _maxAttempts = 10;

  RevieraFcmBridge() {
    _tokenChannel.setMethodCallHandler((MethodCall revieraCall) async {
      if (revieraCall.method == 'setToken') {
        final String revieraTokenString = revieraCall.arguments as String;
        RevieraLogger.RevieraLogInfo(
            'RevieraFcmBridge: got token from native channel = $revieraTokenString');
        if (revieraTokenString.isNotEmpty) {
          RevieraSetToken(revieraTokenString);
        }
      }
    });

    RevieraRestoreToken();
    _requestNativeToken();
    _startRequestTimer();
  }

  Future<void> _requestNativeToken() async {
    try {
      RevieraLogger.RevieraLogInfo('RevieraFcmBridge: request native getToken()');
      final String? token =
      await _tokenChannel.invokeMethod<String>('getToken');
      if (token != null && token.isNotEmpty) {
        RevieraLogger.RevieraLogInfo(
            'RevieraFcmBridge: native getToken() returns $token');
        RevieraSetToken(token);
      } else {
        RevieraLogger.RevieraLogWarn(
            'RevieraFcmBridge: native getToken() returned empty');
      }
    } catch (e) {
      RevieraLogger.RevieraLogWarn('RevieraFcmBridge: getToken invoke error: $e');
    }
  }

  void _startRequestTimer() {
    _requestTimer?.cancel();
    _requestAttempts = 0;

    _requestTimer = Timer.periodic(const Duration(seconds: 5), (Timer t) async {
      if ((RevieraToken ?? '').isNotEmpty) {
        RevieraLogger.RevieraLogInfo(
            'RevieraFcmBridge: token already set, stop request timer');
        t.cancel();
        return;
      }

      if (_requestAttempts >= _maxAttempts) {
        RevieraLogger.RevieraLogWarn(
            'RevieraFcmBridge: max getToken attempts reached, stop timer');
        t.cancel();
        return;
      }

      _requestAttempts++;
      RevieraLogger.RevieraLogInfo(
          'RevieraFcmBridge: retry getToken() attempt #$_requestAttempts');
      await _requestNativeToken();
    });
  }

  Future<void> RevieraRestoreToken() async {
    try {
      final SharedPreferences revieraPrefs = await SharedPreferences.getInstance();
      final String? revieraCachedToken =
      revieraPrefs.getString(revieraCachedFcmKey);
      if (revieraCachedToken != null && revieraCachedToken.isNotEmpty) {
        RevieraLogger.RevieraLogInfo(
            'RevieraFcmBridge: restored cached token = $revieraCachedToken');
        RevieraSetToken(revieraCachedToken, notify: false);
      }
    } catch (e) {
      RevieraLogger.RevieraLogError('RevieraRestoreToken error: $e');
    }
  }

  Future<void> RevieraPersistToken(String newToken) async {
    try {
      final SharedPreferences revieraPrefs = await SharedPreferences.getInstance();
      await revieraPrefs.setString(revieraCachedFcmKey, newToken);
    } catch (e) {
      RevieraLogger.RevieraLogError('RevieraPersistToken error: $e');
    }
  }

  void RevieraSetToken(
      String newToken, {
        bool notify = true,
      }) {
    RevieraToken = newToken;
    RevieraPersistToken(newToken);

    if (notify) {
      for (final void Function(String) revieraCallback
      in List<void Function(String)>.from(RevieraTokenWaiters)) {
        try {
          revieraCallback(newToken);
        } catch (error) {
          RevieraLogger.RevieraLogWarn('fcm waiter error: $error');
        }
      }
      RevieraTokenWaiters.clear();
    }
  }

  Future<void> RevieraWaitForToken(
      Function(String token) revieraOnToken,
      ) async {
    try {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if ((RevieraToken ?? '').isNotEmpty) {
        revieraOnToken(RevieraToken!);
        return;
      }

      RevieraTokenWaiters.add(revieraOnToken);
    } catch (error) {
      RevieraLogger.RevieraLogError('RevieraWaitForToken error: $error');
    }
  }

  void dispose() {
    _requestTimer?.cancel();
  }
}

// ============================================================================
// Splash / Hall
// ============================================================================

class RevieraHall extends StatefulWidget {
  const RevieraHall({Key? key}) : super(key: key);

  @override
  State<RevieraHall> createState() => _RevieraHallState();
}

class _RevieraHallState extends State<RevieraHall> {
  final RevieraFcmBridge RevieraFcmBridgeInstance = RevieraFcmBridge();
  bool RevieraNavigatedOnce = false;
  Timer? RevieraFallbackTimer;

  @override
  void initState() {
    super.initState();

    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.black,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
    ));

    RevieraFcmBridgeInstance.RevieraWaitForToken((String revieraToken) {
      RevieraGoToHarbor(revieraToken);
    });

    RevieraFallbackTimer = Timer(
      const Duration(seconds: 8),
          () => RevieraGoToHarbor(''),
    );
  }

  void RevieraGoToHarbor(String revieraSignal) {
    if (RevieraNavigatedOnce) return;
    RevieraNavigatedOnce = true;
    RevieraFallbackTimer?.cancel();

    Navigator.pushReplacement(
      context,
      MaterialPageRoute<Widget>(
        builder: (BuildContext context) => RevieraHarbor(RevieraSignal: revieraSignal),
      ),
    );
  }

  @override
  void dispose() {
    RevieraFallbackTimer?.cancel();
    RevieraFcmBridgeInstance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Center(
          child: RivieraLoader(),
        ),
      ),
    );
  }
}

// ============================================================================
// ViewModel + Courier
// ============================================================================

class RevieraBosunViewModel {
  final RevieraDeviceProfile RevieraDeviceProfileInstance;
  final RevieraAnalyticsSpyService RevieraAnalyticsSpyInstance;

  RevieraBosunViewModel({
    required this.RevieraDeviceProfileInstance,
    required this.RevieraAnalyticsSpyInstance,
  });

  Map<String, dynamic> RevieraDeviceMap(String? fcmToken) =>
      RevieraDeviceProfileInstance.RevieraToMap(fcmToken: fcmToken);

  Map<String, dynamic> RevieraAppsFlyerPayload(
      String? token, {
        String? deepLink,
      }) {
    final Map<String, dynamic> onelinkData =
        RevieraAnalyticsSpyInstance.RevieraAppsFlyerOneLinkData ??
            <String, dynamic>{};

    return <String, dynamic>{
      'content': <String, dynamic>{
        'af_data': RevieraAnalyticsSpyInstance.RevieraAppsFlyerData,
        'af_id': RevieraAnalyticsSpyInstance.RevieraAppsFlyerUid,
        'fb_app_name': 'revieramerge',
        'app_name': 'revieramerge',
        'onelink': onelinkData,
        'bundle_identifier': 'com.mergerev.megrrev.revmerge',
        'app_version': '1.4.1',
        'apple_id': '6781738249',
        'fcm_token': token ?? 'no_token',
        'device_id': RevieraDeviceProfileInstance.RevieraDeviceId ?? 'no_device',
        'instance_id':
        RevieraDeviceProfileInstance.RevieraSessionId ?? 'no_instance',
        'platform': RevieraDeviceProfileInstance.RevieraPlatformName ?? 'no_type',
        'os_version': RevieraDeviceProfileInstance.RevieraOsVersion ?? 'no_os',
        'language': RevieraDeviceProfileInstance.RevieraLanguageCode ?? 'en',
        'timezone': RevieraDeviceProfileInstance.RevieraTimezoneName ?? 'UTC',
        'push_enabled': RevieraDeviceProfileInstance.RevieraPushEnabled,
        'useruid': RevieraAnalyticsSpyInstance.RevieraAppsFlyerUid,
        'safearea': RevieraDeviceProfileInstance.RevieraSafeAreaEnabled,
        'safearea_color':
        RevieraDeviceProfileInstance.RevieraSafeAreaColor ?? '',
        'useragent':
        RevieraDeviceProfileInstance.RevieraBaseUserAgent ?? 'unknown_useragent',
        'push':
        RevieraDeviceProfileInstance.RevieraLastPushData ?? <String, dynamic>{},
        'deep': deepLink,
        'fpscashier': RevieraDeviceProfileInstance.revieraCasher,
      },
    };
  }
}

class RevieraCourierService {
  final RevieraBosunViewModel RevieraBosun;
  final InAppWebViewController? Function() RevieraGetWebViewController;

  RevieraCourierService({
    required this.RevieraBosun,
    required this.RevieraGetWebViewController,
  });

  Future<InAppWebViewController?> _waitForController({
    Duration timeout = const Duration(seconds: 10),
    Duration interval = const Duration(milliseconds: 200),
  }) async {
    final RevieraLoggerService logger = RevieraLoggerService();
    final DateTime start = DateTime.now();

    while (DateTime.now().difference(start) < timeout) {
      final InAppWebViewController? c = RevieraGetWebViewController();
      if (c != null) {
        return c;
      }
      await Future<void>.delayed(interval);
    }

    logger.RevieraLogWarn('_waitForController: timeout, controller is still null');
    return null;
  }

  Future<void> RevieraPutDeviceToLocalStorage(String? token) async {
    final InAppWebViewController? revieraController = await _waitForController();
    if (revieraController == null) return;

    final Map<String, dynamic> revieraMap = RevieraBosun.RevieraDeviceMap(token);
    RevieraLoggerService().RevieraLogInfo("applocal (${jsonEncode(revieraMap)});");

    await RevieraSaveJsonToLocalStorageAndPrefs(
      controller: revieraController,
      key: 'app_data',
      data: revieraMap,
    );
  }

  Future<void> RevieraSendRawToPage(
      String? token, {
        String? deepLink,
      }) async {
    final InAppWebViewController? revieraController = await _waitForController();
    if (revieraController == null) return;

    final Map<String, dynamic> revieraPayload =
    RevieraBosun.RevieraAppsFlyerPayload(token, deepLink: deepLink);

    final String revieraJsonString = jsonEncode(revieraPayload);

    RevieraLoggerService().RevieraLogInfo('SendRawData: $revieraJsonString');

    final String jsSafeJson = jsonEncode(revieraJsonString);
    final String jsCode = 'sendRawData($jsSafeJson);';

    try {
      await revieraController.evaluateJavascript(source: jsCode);
    } catch (e, st) {
      RevieraLoggerService()
          .RevieraLogError('RevieraSendRawToPage evaluateJavascript error: $e\n$st');
    }
  }
}

// ============================================================================
// Статистика
// ============================================================================

Future<String> RevieraResolveFinalUrl(
    String startUrl, {
      int maxHops = 10,
    }) async {
  final HttpClient revieraHttpClient = HttpClient();

  try {
    Uri revieraCurrentUri = Uri.parse(startUrl);

    for (int revieraIndex = 0; revieraIndex < maxHops; revieraIndex++) {
      final HttpClientRequest revieraRequest =
      await revieraHttpClient.getUrl(revieraCurrentUri);
      revieraRequest.followRedirects = false;
      final HttpClientResponse revieraResponse = await revieraRequest.close();

      if (revieraResponse.isRedirect) {
        final String? revieraLocationHeader =
        revieraResponse.headers.value(HttpHeaders.locationHeader);
        if (revieraLocationHeader == null || revieraLocationHeader.isEmpty) {
          break;
        }

        final Uri revieraNextUri = Uri.parse(revieraLocationHeader);
        revieraCurrentUri = revieraNextUri.hasScheme
            ? revieraNextUri
            : revieraCurrentUri.resolveUri(revieraNextUri);
        continue;
      }

      return revieraCurrentUri.toString();
    }

    return revieraCurrentUri.toString();
  } catch (error) {
    print('revieraResolveFinalUrl error: $error');
    return startUrl;
  } finally {
    revieraHttpClient.close(force: true);
  }
}

Future<void> RevieraPostStat({
  required String event,
  required int timeStart,
  required String url,
  required int timeFinish,
  required String appSid,
  int? firstPageLoadTs,
}) async {
  try {
    final String revieraResolvedUrl = await RevieraResolveFinalUrl(url);

    final Map<String, dynamic> revieraPayload = <String, dynamic>{
      'event': event,
      'timestart': timeStart,
      'timefinsh': timeFinish,
      'url': revieraResolvedUrl,
      'appleID': '6781738249',
      'open_count': '$appSid/$timeStart',
    };

    print('revieraPostStat $revieraPayload');

    final http.Response revieraResponse = await http.post(
      Uri.parse('$revieraStatEndpoint/$appSid'),
      headers: <String, String>{
        'Content-Type': 'application/json',
      },
      body: jsonEncode(revieraPayload),
    );

    print(
        'revieraPostStat resp=${revieraResponse.statusCode} body=${revieraResponse.body}');
  } catch (error) {
    print('revieraPostStat error: $error');
  }
}

// ============================================================================
// Банковские утилиты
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
    print('RevieraOpenBank error: $e; url=$uri');
  }
  return false;
}

// ============================================================================
// Главный WebView — Harbor
// ============================================================================

class RevieraHarbor extends StatefulWidget {
  final String? RevieraSignal;

  const RevieraHarbor({super.key, required this.RevieraSignal});

  @override
  State<RevieraHarbor> createState() => _RevieraHarborState();
}

class _RevieraHarborState extends State<RevieraHarbor> with WidgetsBindingObserver {
  InAppWebViewController? RevieraWebViewController;

  InAppWebViewController? RevieraPopupWebViewController;
  bool _isPopupVisible = false;
  String? _popupUrl;
  CreateWindowAction? _popupCreateAction;

  bool _popupCanGoBack = false;
  String? _popupCurrentUrl;

  bool _isOpeningExternalNewTab = false;
  final Set<String> _handledNewTabUrls = <String>{};

  Timer? _parentInstallTimer;
  Timer? _popupInstallTimer;

  final String RevieraHomeUrl = 'https://apistor.revieramerge.best/';

  int RevieraWebViewKeyCounter = 0;
  DateTime? RevieraSleepAt;
  bool RevieraVeilVisible = false;
  double RevieraWarmProgress = 0.0;
  late Timer RevieraWarmTimer;
  final int RevieraWarmSeconds = 6;
  bool RevieraCoverVisible = true;

  bool RevieraLoadedOnceSent = false;
  int? RevieraFirstPageTimestamp;

  RevieraCourierService? RevieraCourier;
  RevieraBosunViewModel? RevieraBosunInstance;

  String RevieraCurrentUrl = '';
  int RevieraStartLoadTimestamp = 0;

  final RevieraDeviceProfile RevieraDeviceProfileInstance = RevieraDeviceProfile();
  final RevieraAnalyticsSpyService RevieraAnalyticsSpyInstance =
  RevieraAnalyticsSpyService();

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

  final Set<String> RevieraExternalHosts = <String>{
    't.me',
    'telegram.me',
    'telegram.dog',
    'wa.me',
    'api.whatsapp.com',
    'chat.whatsapp.com',
    'm.me',
    'signal.me',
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

  String? RevieraDeepLinkFromPush;

  String? _baseUserAgent;
  String _currentUserAgent = "";
  String? _currentUrl;

  String? _serverUserAgent;

  bool _safeAreaEnabled = false;
  Color _safeAreaBackgroundColor = const Color(0xFF000000);

  bool _startupSendRawDone = false;

  String? _pendingLoadedJs;

  bool _loadedJsExecutedOnce = false;

  bool _isInGoogleAuth = false;

  List<String> _buttonWhitelist = <String>[];
  bool _showBackButton = false;

  bool _backButtonHiddenAfterTap = false;

  bool _isCurrentlyOnGoogle = false;

  static const MethodChannel _appsFlyerDeepLinkChannel =
  MethodChannel('appsflyer_deeplink_channel');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    RevieraFirstPageTimestamp = DateTime.now().millisecondsSinceEpoch;
    _currentUrl = RevieraHomeUrl;

    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() {
          RevieraCoverVisible = false;
        });
      }
    });

    Future<void>.delayed(const Duration(seconds: 7), () {
      if (!mounted) return;
      setState(() {
        RevieraVeilVisible = true;
      });
    });

    _bindPushChannelFromAppDelegate();
    _bindAppsFlyerDeepLinkChannel();
    RevieraBootHarbor();
  }

  bool _isAboutBlankUrl(String? value) {
    final String u = (value ?? '').trim().toLowerCase();
    return u.isEmpty || u == 'about:blank' || u.startsWith('about:blank');
  }

  bool _isAboutBlankUri(Uri? uri) => _isAboutBlankUrl(uri?.toString());

  void _bindAppsFlyerDeepLinkChannel() {
    _appsFlyerDeepLinkChannel.setMethodCallHandler(
          (MethodCall call) async {
        if (call.method == 'onDeepLink') {
          try {
            final dynamic args = call.arguments;

            Map<String, dynamic> payload;

            print(" Data Deepl link ${args.toString()}");
            if (args is Map) {
              payload = Map<String, dynamic>.from(args as Map);
            } else if (args is String) {
              payload = jsonDecode(args) as Map<String, dynamic>;
            } else {
              payload = <String, dynamic>{'raw': args.toString()};
            }

            RevieraLoggerService().RevieraLogInfo(
              'AppsFlyer onDeepLink from iOS: $payload',
            );

            final dynamic raw = payload['raw'];
            if (raw is Map) {
              final Map<String, dynamic> normalized =
              Map<String, dynamic>.from(raw as Map);

              print("One Link Data $normalized");
              RevieraAnalyticsSpyInstance.RevieraSetOneLinkData(normalized);

              _handleOneLinkDeepNavigation(normalized);
            } else {
              RevieraAnalyticsSpyInstance.RevieraSetOneLinkData(payload);
              _handleOneLinkDeepNavigation(payload);
            }
          } catch (e, st) {
            RevieraLoggerService()
                .RevieraLogError('Error in onDeepLink handler: $e\n$st');
          }
        }
      },
    );
  }

  /// Обработка OneLink deep link — навигация внутри WebView, а не во внешний браузер
  void _handleOneLinkDeepNavigation(Map<String, dynamic> data) {
    try {
      String? targetUrl;

      if (data.containsKey('deep_link_value') &&
          data['deep_link_value'] != null) {
        final String dlv = data['deep_link_value'].toString().trim();
        if (dlv.startsWith('http://') || dlv.startsWith('https://')) {
          targetUrl = dlv;
        }
      }

      if (targetUrl == null &&
          data.containsKey('af_dp') &&
          data['af_dp'] != null) {
        final String afDp = data['af_dp'].toString().trim();
        if (afDp.startsWith('http://') || afDp.startsWith('https://')) {
          targetUrl = afDp;
        }
      }

      if (targetUrl == null &&
          data.containsKey('link') &&
          data['link'] != null) {
        final String link = data['link'].toString().trim();
        if (link.startsWith('http://') || link.startsWith('https://')) {
          targetUrl = link;
        }
      }

      if (targetUrl == null &&
          data.containsKey('clickURL') &&
          data['clickURL'] != null) {
        final String clickUrl = data['clickURL'].toString().trim();
        if (clickUrl.startsWith('http://') || clickUrl.startsWith('https://')) {
          targetUrl = clickUrl;
        }
      }

      if (targetUrl != null && targetUrl.isNotEmpty) {
        RevieraLoggerService().RevieraLogInfo(
            'OneLink deep navigation: loading $targetUrl in WebView');
        RevieraDeepLinkFromPush = targetUrl;

        Future<void>.delayed(const Duration(milliseconds: 500), () {
          RevieraNavigateToUri(targetUrl!);
        });
      } else {
        RevieraLoggerService().RevieraLogInfo(
            'OneLink deep navigation: no target URL found in data, '
                'sending data to page via sendRawData');
      }
    } catch (e, st) {
      RevieraLoggerService()
          .RevieraLogError('_handleOneLinkDeepNavigation error: $e\n$st');
    }
  }

  void _bindPushChannelFromAppDelegate() {
    const MethodChannel pushChannel = MethodChannel('com.example.fcm/push');

    pushChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'setPushData') {
        try {
          Map<String, dynamic> pushData;
          if (call.arguments is Map) {
            pushData = Map<String, dynamic>.from(call.arguments);
            print("Get Push Data $pushData");
          } else if (call.arguments is String) {
            pushData =
            jsonDecode(call.arguments as String) as Map<String, dynamic>;
          } else {
            pushData = <String, dynamic>{'raw': call.arguments.toString()};
          }

          RevieraLoggerService()
              .RevieraLogInfo('Got push data from AppDelegate: $pushData');

          RevieraDeviceProfileInstance.RevieraLastPushData = pushData;

          final dynamic uriRaw = pushData['uri'] ?? pushData['deep_link'];
          if (uriRaw != null && uriRaw.toString().isNotEmpty) {
            final String u = uriRaw.toString();
            RevieraDeepLinkFromPush = u;
            await RevieraSaveCachedDeep(u);
          }
        } catch (e, st) {
          RevieraLoggerService()
              .RevieraLogError('setPushData handler error: $e\n$st');
        }
      }
    });
  }

  bool _isGoogleUrl(Uri uri) {
    final String full = uri.toString().toLowerCase();
    return full.contains('google.com') ||
        full.contains('accounts.google.') ||
        full.contains('googleusercontent.com') ||
        full.contains('gstatic.com');
  }

  Future<void> _applyGoogleUserAgent() async {
    if (RevieraWebViewController == null) return;

    const String googleUa = 'random';

    if (_currentUserAgent == googleUa) {
      RevieraLoggerService()
          .RevieraLogInfo('[UA] Already set to "random" for Google, skip');
      return;
    }

    RevieraLoggerService()
        .RevieraLogInfo('[UA] Applying GOOGLE User-Agent: $googleUa');

    try {
      await RevieraWebViewController!.setSettings(
        settings: InAppWebViewSettings(userAgent: googleUa),
      );
      _currentUserAgent = googleUa;
      _isCurrentlyOnGoogle = true;
      print('[UA] GOOGLE WEBVIEW USER AGENT: $_currentUserAgent');
    } catch (e) {
      RevieraLoggerService()
          .RevieraLogError('Error setting Google User-Agent: $e');
    }
  }

  Future<void> _applyGoogleUserAgentForPopup() async {
    if (RevieraPopupWebViewController == null) return;

    const String googleUa = 'random';

    RevieraLoggerService()
        .RevieraLogInfo('[UA] Applying GOOGLE User-Agent to POPUP: $googleUa');

    try {
      await RevieraPopupWebViewController!.setSettings(
        settings: InAppWebViewSettings(userAgent: googleUa),
      );
      print('[UA] GOOGLE POPUP USER AGENT: $googleUa');
    } catch (e) {
      RevieraLoggerService()
          .RevieraLogError('Error setting Google User-Agent for popup: $e');
    }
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

  Future<void> _applyUserAgent({String? fullua, String? uatail}) async {
    if (RevieraWebViewController == null) return;

    if (_baseUserAgent == null || _baseUserAgent!.trim().isEmpty) {
      try {
        final ua = await RevieraWebViewController!.evaluateJavascript(
          source: "navigator.userAgent",
        );
        if (ua is String && ua.trim().isNotEmpty) {
          _baseUserAgent = ua.trim();
          _currentUserAgent = _baseUserAgent!;
          RevieraDeviceProfileInstance.RevieraBaseUserAgent = _baseUserAgent;
          RevieraLoggerService()
              .RevieraLogInfo('Base User-Agent detected: $_baseUserAgent');
        }
      } catch (e) {
        RevieraLoggerService()
            .RevieraLogWarn('Failed to get base userAgent from JS: $e');
      }
    }

    if (_baseUserAgent == null || _baseUserAgent!.trim().isEmpty) {
      RevieraLoggerService()
          .RevieraLogWarn('Base User-Agent is still null/empty, skip UA update');
      return;
    }

    RevieraLoggerService().RevieraLogInfo(
        'Server UA payload: fullua="$fullua", uatail="$uatail", base="$_baseUserAgent"');

    String newUa;
    if (fullua != null && fullua.trim().isNotEmpty) {
      newUa = fullua.trim();
    } else if (uatail != null && uatail.trim().isNotEmpty) {
      newUa = "${_baseUserAgent!}/${uatail.trim()}";
    } else {
      newUa = "${_baseUserAgent!}";
    }

    _serverUserAgent = newUa;
    RevieraLoggerService()
        .RevieraLogInfo('Server UA calculated and stored: $_serverUserAgent');
  }

  Future<void> _applyNormalUserAgentIfNeeded() async {
    if (RevieraWebViewController == null) return;

    if (_isCurrentlyOnGoogle) {
      RevieraLoggerService().RevieraLogInfo(
          '[UA] Currently on Google page, keeping "random" UA');
      return;
    }

    final String targetUa = _serverUserAgent ?? _baseUserAgent ?? 'random';

    if (targetUa == _currentUserAgent) {
      RevieraLoggerService()
          .RevieraLogInfo('Normal UA unchanged, keeping: $_currentUserAgent');
      return;
    }

    RevieraLoggerService()
        .RevieraLogInfo('Applying NORMAL WebView User-Agent: $targetUa');

    try {
      await RevieraWebViewController!.setSettings(
        settings: InAppWebViewSettings(userAgent: targetUa),
      );
      _currentUserAgent = targetUa;
      print('[UA] NORMAL WEBVIEW USER AGENT: $_currentUserAgent');
    } catch (e) {
      RevieraLoggerService()
          .RevieraLogError('Error while setting normal User-Agent "$targetUa": $e');
    }
  }

  Future<void> _switchUserAgentForUrl(Uri? uri) async {
    if (uri == null) return;

    if (_isGoogleUrl(uri)) {
      _isCurrentlyOnGoogle = true;
      await _applyGoogleUserAgent();
    } else {
      if (_isCurrentlyOnGoogle) {
        _isCurrentlyOnGoogle = false;
      }
      await _applyNormalUserAgentIfNeeded();
    }
  }

  Future<void> revieraPrintJsUserAgent() async {
    if (RevieraWebViewController == null) return;

    try {
      final ua = await RevieraWebViewController!.evaluateJavascript(
        source: "navigator.userAgent",
      );

      if (ua is String) {
        print('[JS UA] navigator.userAgent = $ua');
      } else {
        print('[JS UA] navigator.userAgent (non-string) = $ua');
      }
    } catch (e, st) {
      print('Error reading navigator.userAgent: $e\n$st');
    }
  }

  Future<void> revieraDebugPrintCurrentUserAgent() async {
    RevieraLoggerService()
        .RevieraLogInfo('[STATE UA] _currentUserAgent = $_currentUserAgent');
    await revieraPrintJsUserAgent();
  }

  Future<void> RevieraLoadLoadedFlag() async {
    final SharedPreferences revieraPrefs = await SharedPreferences.getInstance();
    RevieraLoadedOnceSent = revieraPrefs.getBool(revieraLoadedOnceKey) ?? false;
  }

  Future<void> RevieraSaveLoadedFlag() async {
    final SharedPreferences revieraPrefs = await SharedPreferences.getInstance();
    await revieraPrefs.setBool(revieraLoadedOnceKey, true);
    RevieraLoadedOnceSent = true;
  }

  Future<void> RevieraLoadCachedDeep() async {
    try {
      final SharedPreferences revieraPrefs = await SharedPreferences.getInstance();
      final String? revieraCached = revieraPrefs.getString(revieraCachedDeepKey);
      if ((revieraCached ?? '').isNotEmpty) {
        RevieraDeepLinkFromPush = revieraCached;
      }
    } catch (_) {}
  }

  Future<void> RevieraSaveCachedDeep(String uri) async {
    try {
      final SharedPreferences revieraPrefs = await SharedPreferences.getInstance();
      await revieraPrefs.setString(revieraCachedDeepKey, uri);
    } catch (_) {}
  }

  Future<void> RevieraSendLoadedOnce({
    required String url,
    required int timestart,
  }) async {
    if (RevieraLoadedOnceSent) return;

    final int revieraNow = DateTime.now().millisecondsSinceEpoch;

    await RevieraPostStat(
      event: 'Loaded',
      timeStart: timestart,
      timeFinish: revieraNow,
      url: url,
      appSid: RevieraAnalyticsSpyInstance.RevieraAppsFlyerUid,
      firstPageLoadTs: RevieraFirstPageTimestamp,
    );

    await RevieraSaveLoadedFlag();
  }

  void RevieraBootHarbor() {
    RevieraStartWarmProgress();
    RevieraWireFcmHandlers();
    RevieraAnalyticsSpyInstance.RevieraStartTracking(
      onUpdate: () => setState(() {}),
    );
    RevieraBindNotificationTap();
    RevieraPrepareDeviceProfile();
  }

  void RevieraWireFcmHandlers() {
    FirebaseMessaging.onMessage.listen((RemoteMessage revieraMessage) async {
      final dynamic revieraLink = revieraMessage.data['uri'];
      if (revieraLink != null) {
        final String revieraUri = revieraLink.toString();
        RevieraDeepLinkFromPush = revieraUri;
        await RevieraSaveCachedDeep(revieraUri);
      } else {
        RevieraResetHomeAfterDelay();
      }
    });

    FirebaseMessaging.onMessageOpenedApp
        .listen((RemoteMessage revieraMessage) async {
      final dynamic revieraLink = revieraMessage.data['uri'];
      if (revieraLink != null) {
        final String revieraUri = revieraLink.toString();
        RevieraDeepLinkFromPush = revieraUri;
        await RevieraSaveCachedDeep(revieraUri);

        RevieraNavigateToUri(revieraUri);

        await RevieraPushDeviceInfo();
        await RevieraPushAppsFlyerData();
      } else {
        RevieraResetHomeAfterDelay();
      }
    });
  }

  void RevieraBindNotificationTap() {
    MethodChannel('com.example.fcm/notification')
        .setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onNotificationTap') {
        final Map<String, dynamic> revieraPayload =
        Map<String, dynamic>.from(call.arguments);
        final String? revieraUriRaw = revieraPayload['uri']?.toString();

        if (revieraUriRaw != null &&
            revieraUriRaw.isNotEmpty &&
            !revieraUriRaw.contains('Нет URI')) {
          final String revieraUri = revieraUriRaw;
          RevieraDeepLinkFromPush = revieraUri;
          await RevieraSaveCachedDeep(revieraUri);

          if (!context.mounted) return;

          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute<Widget>(
              builder: (BuildContext context) => RevieraTableView(revieraUri),
            ),
                (Route<dynamic> route) => false,
          );

          await RevieraPushDeviceInfo();
          await RevieraPushAppsFlyerData();
        }
      }
    });
  }

  Future<void> RevieraPrepareDeviceProfile() async {
    try {
      await RevieraDeviceProfileInstance.RevieraInitialize();

      final FirebaseMessaging revieraMessaging = FirebaseMessaging.instance;
      final NotificationSettings revieraSettings =
      await revieraMessaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      RevieraDeviceProfileInstance.RevieraPushEnabled =
          revieraSettings.authorizationStatus ==
              AuthorizationStatus.authorized ||
              revieraSettings.authorizationStatus ==
                  AuthorizationStatus.provisional;

      await RevieraLoadLoadedFlag();
      await RevieraLoadCachedDeep();

      RevieraBosunInstance = RevieraBosunViewModel(
        RevieraDeviceProfileInstance: RevieraDeviceProfileInstance,
        RevieraAnalyticsSpyInstance: RevieraAnalyticsSpyInstance,
      );

      RevieraCourier = RevieraCourierService(
        RevieraBosun: RevieraBosunInstance!,
        RevieraGetWebViewController: () => RevieraWebViewController,
      );
    } catch (error) {
      RevieraLoggerService().RevieraLogError('prepareDeviceProfile fail: $error');
    }
  }

  void RevieraNavigateToUri(String link) async {
    try {
      await RevieraWebViewController?.loadUrl(
        urlRequest: URLRequest(url: WebUri(link)),
      );
    } catch (error) {
      RevieraLoggerService().RevieraLogError('navigate error: $error');
    }
  }

  void RevieraResetHomeAfterDelay() {
    Future<void>.delayed(const Duration(seconds: 3), () {
      try {
        RevieraWebViewController?.loadUrl(
          urlRequest: URLRequest(url: WebUri(RevieraHomeUrl)),
        );
      } catch (_) {}
    });
  }

  String? _resolveTokenForShip() {
    if (widget.RevieraSignal != null && widget.RevieraSignal!.isNotEmpty) {
      return widget.RevieraSignal;
    }
    return null;
  }

  Future<void> _sendAllDataToPageTwice() async {
    await RevieraPushDeviceInfo();

    Future<void>.delayed(const Duration(seconds: 6), () async {
      await RevieraPushDeviceInfo();
      await RevieraPushAppsFlyerData();
    });
  }

  Future<void> RevieraPushDeviceInfo() async {
    final String? revieraToken = _resolveTokenForShip();

    try {
      await RevieraCourier?.RevieraPutDeviceToLocalStorage(revieraToken);
    } catch (error) {
      RevieraLoggerService().RevieraLogError('pushDeviceInfo error: $error');
    }
  }

  Future<void> RevieraPushAppsFlyerData() async {
    final String? revieraToken = _resolveTokenForShip();

    try {
      await RevieraCourier?.RevieraSendRawToPage(
        revieraToken,
        deepLink: RevieraDeepLinkFromPush,
      );
    } catch (error) {
      RevieraLoggerService().RevieraLogError('pushAppsFlyerData error: $error');
    }
  }

  void RevieraStartWarmProgress() {
    int revieraTick = 0;
    RevieraWarmProgress = 0.0;

    RevieraWarmTimer =
        Timer.periodic(const Duration(milliseconds: 100), (Timer timer) {
          if (!mounted) return;

          setState(() {
            revieraTick++;
            RevieraWarmProgress = revieraTick / (RevieraWarmSeconds * 10);

            if (RevieraWarmProgress >= 1.0) {
              RevieraWarmProgress = 1.0;
              RevieraWarmTimer.cancel();
            }
          });
        });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      RevieraSleepAt = DateTime.now();
    }

    if (state == AppLifecycleState.resumed) {
      if (Platform.isIOS && RevieraSleepAt != null) {
        final DateTime revieraNow = DateTime.now();
        final Duration revieraDrift = revieraNow.difference(RevieraSleepAt!);

        if (revieraDrift > const Duration(minutes: 25)) {
          RevieraReboardHarbor();
        }
      }
      RevieraSleepAt = null;
    }
  }

  void RevieraReboardHarbor() {
    if (!mounted) return;

    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (!mounted) return;

      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute<Widget>(
          builder: (BuildContext context) =>
              RevieraHarbor(RevieraSignal: widget.RevieraSignal),
        ),
            (Route<dynamic> route) => false,
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    RevieraWarmTimer.cancel();

    _parentInstallTimer?.cancel();
    _popupInstallTimer?.cancel();

    RevieraWebViewController = null;
    RevieraPopupWebViewController = null;

    super.dispose();
  }

  bool RevieraIsBareEmail(Uri uri) {
    final String revieraScheme = uri.scheme;
    if (revieraScheme.isNotEmpty) return false;
    final String revieraRaw = uri.toString();
    return revieraRaw.contains('@') && !revieraRaw.contains(' ');
  }

  Uri RevieraToMailto(Uri uri) {
    final String revieraFull = uri.toString();
    final List<String> revieraParts = revieraFull.split('?');
    final String revieraEmail = revieraParts.first;
    final Map<String, String> revieraQueryParams = revieraParts.length > 1
        ? Uri.splitQueryString(revieraParts[1])
        : <String, String>{};

    return Uri(
      scheme: 'mailto',
      path: revieraEmail,
      queryParameters: revieraQueryParams.isEmpty ? null : revieraQueryParams,
    );
  }

  Future<bool> RevieraOpenMailExternal(Uri mailto) async {
    try {
      final String scheme = mailto.scheme.toLowerCase();
      final String path = mailto.path.toLowerCase();

      RevieraLoggerService().RevieraLogInfo(
          'RevieraOpenMailExternal: scheme=$scheme path=$path uri=$mailto');

      if (scheme != 'mailto') {
        final bool ok = await launchUrl(
          mailto,
          mode: LaunchMode.externalApplication,
        );
        RevieraLoggerService()
            .RevieraLogInfo('RevieraOpenMailExternal: non-mailto result=$ok');
        return ok;
      }

      final bool can = await canLaunchUrl(mailto);
      RevieraLoggerService()
          .RevieraLogInfo('RevieraOpenMailExternal: canLaunchUrl(mailto) = $can');

      if (can) {
        final bool ok = await launchUrl(
          mailto,
          mode: LaunchMode.externalApplication,
        );
        RevieraLoggerService()
            .RevieraLogInfo('RevieraOpenMailExternal: externalApplication result=$ok');
        if (ok) return true;
      }

      RevieraLoggerService().RevieraLogWarn(
          'RevieraOpenMailExternal: no native handler for mailto, fallback to Gmail Web');
      final Uri gmailUri = RevieraGmailizeMailto(mailto);
      final bool webOk = await RevieraOpenWeb(gmailUri);
      RevieraLoggerService()
          .RevieraLogInfo('RevieraOpenMailExternal: Gmail Web fallback result=$webOk');
      return webOk;
    } catch (e, st) {
      RevieraLoggerService()
          .RevieraLogError('RevieraOpenMailExternal error: $e\n$st; url=$mailto');
      return false;
    }
  }

  Future<bool> RevieraOpenMailWeb(Uri mailto) async {
    final Uri revieraGmailUri = RevieraGmailizeMailto(mailto);
    return RevieraOpenWeb(revieraGmailUri);
  }

  Uri RevieraGmailizeMailto(Uri mailUri) {
    final Map<String, String> revieraQueryParams = mailUri.queryParameters;

    final Map<String, String> revieraParams = <String, String>{
      'view': 'cm',
      'fs': '1',
      if (mailUri.path.isNotEmpty) 'to': mailUri.path,
      if ((revieraQueryParams['subject'] ?? '').isNotEmpty)
        'su': revieraQueryParams['subject']!,
      if ((revieraQueryParams['body'] ?? '').isNotEmpty)
        'body': revieraQueryParams['body']!,
      if ((revieraQueryParams['cc'] ?? '').isNotEmpty)
        'cc': revieraQueryParams['cc']!,
      if ((revieraQueryParams['bcc'] ?? '').isNotEmpty)
        'bcc': revieraQueryParams['bcc']!,
    };

    return Uri.https('mail.google.com', '/mail/', revieraParams);
  }

  bool RevieraIsPlatformLink(Uri uri) {
    final String revieraScheme = uri.scheme.toLowerCase();
    if (RevieraSpecialSchemes.contains(revieraScheme)) {
      return true;
    }

    if (revieraScheme == 'http' || revieraScheme == 'https') {
      final String revieraHost = uri.host.toLowerCase();

      if (RevieraExternalHosts.contains(revieraHost)) {
        return true;
      }

      if (revieraHost.endsWith('t.me')) return true;
      if (revieraHost.endsWith('wa.me')) return true;
      if (revieraHost.endsWith('m.me')) return true;
      if (revieraHost.endsWith('signal.me')) return true;
      if (revieraHost.endsWith('facebook.com')) return true;
      if (revieraHost.endsWith('instagram.com')) return true;
      if (revieraHost.endsWith('twitter.com')) return true;
      if (revieraHost.endsWith('x.com')) return true;
    }

    return false;
  }

  String RevieraDigitsOnly(String source) =>
      source.replaceAll(RegExp(r'[^0-9+]'), '');

  Uri RevieraHttpizePlatformUri(Uri uri) {
    final String revieraScheme = uri.scheme.toLowerCase();

    if (revieraScheme == 'tg' || revieraScheme == 'telegram') {
      final Map<String, String> revieraQp = uri.queryParameters;
      final String? revieraDomain = revieraQp['domain'];

      if (revieraDomain != null && revieraDomain.isNotEmpty) {
        return Uri.https(
          't.me',
          '/$revieraDomain',
          <String, String>{
            if (revieraQp['start'] != null) 'start': revieraQp['start']!,
          },
        );
      }

      final String revieraPath = uri.path.isNotEmpty ? uri.path : '';

      return Uri.https(
        't.me',
        '/$revieraPath',
        uri.queryParameters.isEmpty ? null : uri.queryParameters,
      );
    }

    if ((revieraScheme == 'http' || revieraScheme == 'https') &&
        uri.host.toLowerCase().endsWith('t.me')) {
      return uri;
    }

    if (revieraScheme == 'viber') {
      return uri;
    }

    if (revieraScheme == 'whatsapp') {
      final Map<String, String> revieraQp = uri.queryParameters;
      final String? revieraPhone = revieraQp['phone'];
      final String? revieraText = revieraQp['text'];

      if (revieraPhone != null && revieraPhone.isNotEmpty) {
        return Uri.https(
          'wa.me',
          '/${RevieraDigitsOnly(revieraPhone)}',
          <String, String>{
            if (revieraText != null && revieraText.isNotEmpty) 'text': revieraText,
          },
        );
      }

      return Uri.https(
        'wa.me',
        '/',
        <String, String>{
          if (revieraText != null && revieraText.isNotEmpty) 'text': revieraText,
        },
      );
    }

    if ((revieraScheme == 'http' || revieraScheme == 'https') &&
        (uri.host.toLowerCase().endsWith('wa.me') ||
            uri.host.toLowerCase().endsWith('whatsapp.com'))) {
      return uri;
    }

    if (revieraScheme == 'skype') {
      return uri;
    }

    if (revieraScheme == 'fb-messenger') {
      final String revieraPath =
      uri.pathSegments.isNotEmpty ? uri.pathSegments.join('/') : '';
      final Map<String, String> revieraQp = uri.queryParameters;

      final String revieraId = revieraQp['id'] ?? revieraQp['user'] ?? revieraPath;

      if (revieraId.isNotEmpty) {
        return Uri.https(
          'm.me',
          '/$revieraId',
          uri.queryParameters.isEmpty ? null : uri.queryParameters,
        );
      }

      return Uri.https(
        'm.me',
        '/',
        uri.queryParameters.isEmpty ? null : uri.queryParameters,
      );
    }

    if (revieraScheme == 'sgnl') {
      final Map<String, String> revieraQp = uri.queryParameters;
      final String? revieraPhone = revieraQp['phone'];
      final String? revieraUsername = revieraQp['username'];

      if (revieraPhone != null && revieraPhone.isNotEmpty) {
        return Uri.https(
          'signal.me',
          '/#p/${RevieraDigitsOnly(revieraPhone)}',
        );
      }

      if (revieraUsername != null && revieraUsername.isNotEmpty) {
        return Uri.https(
          'signal.me',
          '/#u/$revieraUsername',
        );
      }

      final String revieraPath = uri.pathSegments.join('/');
      if (revieraPath.isNotEmpty) {
        return Uri.https(
          'signal.me',
          '/$revieraPath',
          uri.queryParameters.isEmpty ? null : uri.queryParameters,
        );
      }

      return uri;
    }

    if (revieraScheme == 'tel') {
      return Uri.parse('tel:${RevieraDigitsOnly(uri.path)}');
    }

    if (revieraScheme == 'mailto') {
      return uri;
    }

    if (revieraScheme == 'bnl') {
      final String revieraNewPath = uri.path.isNotEmpty ? uri.path : '';
      return Uri.https(
        'bnl.com',
        '/$revieraNewPath',
        uri.queryParameters.isEmpty ? null : uri.queryParameters,
      );
    }

    return uri;
  }

  Future<bool> RevieraOpenWeb(Uri uri) async {
    try {
      if (await launchUrl(
        uri,
        mode: LaunchMode.inAppBrowserView,
      )) {
        return true;
      }

      return await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (error) {
      try {
        return await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        return false;
      }
    }
  }

  Future<bool> RevieraOpenExternal(Uri uri) async {
    try {
      return await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (error) {
      return false;
    }
  }

  void RevieraHandleServerSavedata(String savedata) {
    print('onServerResponse savedata: $savedata');
  }

  Color _parseHexColor(String hex) {
    String value = hex.trim();
    if (value.startsWith('#')) value = value.substring(1);
    if (value.length == 6) {
      value = 'FF$value';
    }
    final intColor = int.tryParse(value, radix: 16) ?? 0xFF000000;
    return Color(intColor);
  }

  Future<void> _updateAppDataInLocalStorageFromProfile() async {
    final InAppWebViewController? controller = RevieraWebViewController;
    if (controller == null) return;

    final String? token = _resolveTokenForShip();
    final Map<String, dynamic> map =
    RevieraDeviceProfileInstance.RevieraToMap(fcmToken: token);

    RevieraLoggerService()
        .RevieraLogInfo('updateAppDataFromProfile: ${jsonEncode(map)}');

    await RevieraSaveJsonToLocalStorageAndPrefs(
      controller: controller,
      key: 'app_data',
      data: map,
    );
  }

  void _updateExtraDataFromServerPayload(Map<dynamic, dynamic> root) {
    try {
      final dynamic adataRaw = root['adata'];
      if (adataRaw is Map) {
        final Map adata = adataRaw;

        final dynamic buttonswlRaw = adata['buttonswl'];
        if (buttonswlRaw is List) {
          final List<String> list = buttonswlRaw
              .where((e) => e != null)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList();
          setState(() {
            _buttonWhitelist = list;
          });
          RevieraLoggerService()
              .RevieraLogInfo('buttonswl updated: $_buttonWhitelist');
          _updateBackButtonVisibility();
        }

        if (adata.containsKey('fpscashier')) {
          final dynamic fpsRaw = adata['fpscashier'];
          bool? fpsValue;

          if (fpsRaw is bool) {
            fpsValue = fpsRaw;
          } else if (fpsRaw is num) {
            fpsValue = fpsRaw != 0;
          } else if (fpsRaw is String) {
            final String v = fpsRaw.toLowerCase().trim();
            if (v == 'true' || v == '1' || v == 'yes') fpsValue = true;
            if (v == 'false' || v == '0' || v == 'no') fpsValue = false;
          }

          if (fpsValue != null) {
            final bool old = RevieraDeviceProfileInstance.revieraCasher;
            RevieraDeviceProfileInstance.revieraCasher = fpsValue;
            RevieraLoggerService().RevieraLogInfo(
                'fpscashier updated from server payload: $fpsValue');

            _updateAppDataInLocalStorageFromProfile();

            if (!old && fpsValue && RevieraWebViewController != null) {
              RevieraLoggerService().RevieraLogInfo(
                  'fpscashier switched to true, installing JS hooks now');
              _scheduleSafeInstall(RevieraWebViewController!, label: 'parent');
            }
          }
        }

        final dynamic savelsRaw = adata['savels'];
        if (savelsRaw is Map) {
          RevieraDeviceProfileInstance.RevieraSavels =
          Map<String, dynamic>.from(savelsRaw);
          RevieraLoggerService().RevieraLogInfo(
              'savels stored in profile: ${RevieraDeviceProfileInstance.RevieraSavels}');
          _updateAppDataInLocalStorageFromProfile();
        }
      }
    } catch (e, st) {
      RevieraLoggerService()
          .RevieraLogError('Error in _updateExtraDataFromServerPayload: $e\n$st');
    }
  }

  void _updateSafeAreaFromServerPayload(Map<dynamic, dynamic> root) {
    RevieraLoggerService()
        .RevieraLogInfo('SAFEAREA RAW PAYLOAD: ${jsonEncode(root)}');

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

    RevieraLoggerService().RevieraLogInfo(
        'SAFEAREA PARSED: enabled=$safearea, light=$bgLightHex, dark=$bgDarkHex');

    if (safearea == null) {
      return;
    }

    final Brightness platformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;

    String? chosenHex;
    if (platformBrightness == Brightness.light) {
      chosenHex = bgLightHex ?? bgDarkHex;
    } else {
      chosenHex = bgDarkHex ?? bgLightHex;
    }

    final bool enabled = safearea;
    Color background =
    enabled ? const Color(0xFF1A1A22) : const Color(0xFF000000);

    if (enabled && chosenHex != null && chosenHex.isNotEmpty) {
      background = _parseHexColor(chosenHex);
    }

    setState(() {
      _safeAreaEnabled = enabled;
      _safeAreaBackgroundColor = background;
      RevieraDeviceProfileInstance.RevieraSafeAreaEnabled = enabled;
      RevieraDeviceProfileInstance.RevieraSafeAreaColor =
      enabled ? (chosenHex ?? '#1A1A22') : '';
    });

    () async {
      try {
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        await prefs.setBool('safearea_enabled', enabled);
        await prefs.setString(
          'safearea_color',
          RevieraDeviceProfileInstance.RevieraSafeAreaColor ?? '',
        );
        RevieraLoggerService().RevieraLogInfo(
          'SafeArea saved to prefs: enabled=$enabled, color="${RevieraDeviceProfileInstance.RevieraSafeAreaColor}"',
        );
      } catch (e, st) {
        RevieraLoggerService().RevieraLogError(
            'Error saving SafeArea to prefs: $e\n$st');
      }
    }();

    RevieraLoggerService().RevieraLogInfo(
        'SAFEAREA STATE UPDATED: enabled=$_safeAreaEnabled, color=$_safeAreaBackgroundColor (brightness=$platformBrightness)');
  }

  bool _matchesButtonWhitelist(String url) {
    if (url.isEmpty) return false;
    if (_buttonWhitelist.isEmpty) return false;
    Uri? uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      return false;
    }

    final String host = uri.host.toLowerCase();
    final String full = uri.toString();

    for (final String item in _buttonWhitelist) {
      final String trimmed = item.trim();
      if (trimmed.isEmpty) continue;

      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        if (full.startsWith(trimmed)) return true;
      } else {
        final String domain = trimmed.toLowerCase();
        if (host == domain || host.endsWith('.$domain')) return true;
      }
    }

    return false;
  }

  Future<void> _updateBackButtonVisibility() async {
    final String current = _currentUrl ?? RevieraCurrentUrl;
    final bool shouldShow = _matchesButtonWhitelist(current);

    if (_backButtonHiddenAfterTap) {
      _backButtonHiddenAfterTap = false;
    }

    if (shouldShow != _showBackButton) {
      if (mounted) {
        setState(() {
          _showBackButton = shouldShow;
        });
      } else {
        _showBackButton = shouldShow;
      }
    }
  }

  Future<void> _handleBackButtonPressed() async {
    if (mounted) {
      setState(() {
        _backButtonHiddenAfterTap = true;
        _showBackButton = false;
      });
    } else {
      _backButtonHiddenAfterTap = true;
      _showBackButton = false;
    }

    if (_isPopupVisible) {
      await _handlePopupBackPressed();
      return;
    }

    if (RevieraWebViewController == null) return;
    try {
      if (await RevieraWebViewController!.canGoBack()) {
        await RevieraWebViewController!.goBack();
      } else {
        await RevieraWebViewController!.loadUrl(
          urlRequest: URLRequest(url: WebUri(RevieraHomeUrl)),
        );
      }
    } catch (e, st) {
      RevieraLoggerService()
          .RevieraLogError('Error on back button pressed: $e\n$st');
    }
  }

  InAppWebViewSettings _mainWebViewSettings() {
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      isInspectable: true,
      disableDefaultErrorPage: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      allowsPictureInPictureMediaPlayback: true,
      useOnDownloadStart: true,
      javaScriptCanOpenWindowsAutomatically: true,
      useShouldOverrideUrlLoading: true,
      supportMultipleWindows: true,
      transparentBackground: true,
      thirdPartyCookiesEnabled: true,
      sharedCookiesEnabled: true,
      domStorageEnabled: true,
      databaseEnabled: true,
      cacheEnabled: true,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
      allowsBackForwardNavigationGestures: true,
    );
  }

  InAppWebViewSettings _popupWebViewSettings() {
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      isInspectable: true,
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

  Future<void> _safeEvaluateJavascript(
      InAppWebViewController? controller, {
        required String source,
        String debugName = 'js',
      }) async {
    if (controller == null) return;
    if (!mounted) return;

    try {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (!mounted) return;
      await controller.evaluateJavascript(source: source);
    } catch (e) {
      print('WERLOG: safeEvaluateJavascript error [$debugName]: $e');
    }
  }

  Future<void> _installJsErrorLogger(InAppWebViewController controller) async {
    await _safeEvaluateJavascript(
      controller,
      debugName: 'installJsErrorLogger',
      source: r'''
        (function() {
          if (window.__ncupJsLoggerInstalled) return;
          window.__ncupJsLoggerInstalled = true;

          function serializeError(err) {
            try {
              if (!err) return null;
              var plain = {};
              Object.getOwnPropertyNames(err).forEach(function(key) {
                plain[key] = err[key];
              });
              return plain;
            } catch (_) {
              return { message: String(err) };
            }
          }

          window.onerror = function(message, source, lineno, colno, error) {
            try {
              var payload = {
                type: 'onerror',
                message: String(message || ''),
                source: String(source || ''),
                lineno: lineno || 0,
                colno: colno || 0,
                error: serializeError(error)
              };
              if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
                window.flutter_inappwebview.callHandler('NcupJSLogger', payload);
              }
            } catch (e) {
              console.log('NcupJSLogger onerror inner fail', e);
            }
          };

          window.addEventListener('unhandledrejection', function(event) {
            try {
              var reason = event.reason;
              var payload = {
                type: 'unhandledrejection',
                reason: serializeError(reason) || { message: String(reason || '') }
              };
              if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
                window.flutter_inappwebview.callHandler('NcupJSLogger', payload);
              }
            } catch (e) {
              console.log('NcupJSLogger unhandledrejection inner fail', e);
            }
          });
        })();
      ''',
    );
  }

  Future<void> _installPostMessageBridge(
      InAppWebViewController controller, {
        required String label,
      }) async {
    await _safeEvaluateJavascript(
      controller,
      debugName: 'installPostMessageBridge-$label',
      source: '''
        (function() {
          if (window.__ncupPostMessageBridgeInstalled_$label) return;
          window.__ncupPostMessageBridgeInstalled_$label = true;

          window.addEventListener('message', function(event) {
            try {
              var dataRaw = event.data;
              var dataString;
              try {
                dataString = JSON.stringify(dataRaw);
              } catch (e) {
                dataString = String(dataRaw);
              }

              var hasBridge = !!(window.flutter_inappwebview && window.flutter_inappwebview.callHandler);

              var payload = {
                label: '$label',
                origin: String(event.origin || ''),
                data: dataString,
                href: String(window.location.href || '')
              };

              if (hasBridge) {
                window.flutter_inappwebview.callHandler('NcupPostMessage', payload);
              }

              try {
                var parsed = dataRaw;
                if (typeof parsed === 'string') {
                  parsed = JSON.parse(parsed);
                }
                if (parsed && parsed.type === 'newTab' && parsed.url) {
                  if (hasBridge) {
                    window.flutter_inappwebview.callHandler('NcupCheckoutAction', parsed);
                  }
                }
              } catch (parseErr) {}
            } catch (e) {}
          });
        })();
      ''',
    );
  }

  Future<void> _installCheckoutInterceptor(
      InAppWebViewController controller,
      ) async {
    await _safeEvaluateJavascript(
      controller,
      debugName: 'installCheckoutInterceptor',
      source: r'''
        (function() {
          if (window.__ncupCheckoutInterceptorInstalled) return;
          window.__ncupCheckoutInterceptorInstalled = true;

          function sendToFlutter(data) {
            try {
              if (!data || typeof data !== 'object') return;
              if (data.type === 'newTab' && data.url) {
                console.log('[NCUP checkout interceptor] newTab:', data.url);
                if (
                  window.flutter_inappwebview &&
                  window.flutter_inappwebview.callHandler
                ) {
                  window.flutter_inappwebview.callHandler(
                    'NcupCheckoutAction',
                    data
                  );
                }
              }
            } catch (e) {
              console.log('[NCUP checkout interceptor] send error', e);
            }
          }

          function tryParseMaybeJson(value) {
            try {
              if (!value) return null;
              if (typeof value === 'object') {
                return value;
              }
              if (typeof value === 'string') {
                return JSON.parse(value);
              }
              return null;
            } catch (e) {
              return null;
            }
          }

          function tryHandlePayload(payload) {
            try {
              var data = tryParseMaybeJson(payload);
              if (!data) return;

              if (Array.isArray(data)) {
                data.forEach(function(item) {
                  if (item && item.type === 'newTab' && item.url) {
                    sendToFlutter(item);
                  }
                });
                return;
              }

              if (data.type === 'newTab' && data.url) {
                sendToFlutter(data);
                return;
              }

              if (data.savedata) {
                var saved = tryParseMaybeJson(data.savedata);
                if (saved && saved.type === 'newTab' && saved.url) {
                  sendToFlutter(saved);
                  return;
                }
              }

              if (data.data) {
                var nested = tryParseMaybeJson(data.data);
                if (nested && nested.type === 'newTab' && nested.url) {
                  sendToFlutter(nested);
                  return;
                }
              }

              if (data.content) {
                var content = tryParseMaybeJson(data.content);
                if (content && content.type === 'newTab' && content.url) {
                  sendToFlutter(content);
                  return;
                }
              }
            } catch (e) {
              console.log('[NCUP checkout interceptor] handle error', e);
            }
          }

          var originalFetch = window.fetch;
          if (originalFetch) {
            window.fetch = function() {
              return originalFetch.apply(this, arguments).then(function(response) {
                try {
                  var cloned = response.clone();
                  cloned.text().then(function(text) {
                    tryHandlePayload(text);
                  }).catch(function() {});
                } catch (e) {}
                return response;
              });
            };
          }

          var OriginalXHR = window.XMLHttpRequest;
          if (OriginalXHR) {
            window.XMLHttpRequest = function() {
              var xhr = new OriginalXHR();
              var originalOpen = xhr.open;
              var originalSend = xhr.send;

              xhr.open = function() {
                return originalOpen.apply(xhr, arguments);
              };

              xhr.send = function() {
                xhr.addEventListener('load', function() {
                  try {
                    tryHandlePayload(xhr.responseText);
                  } catch (e) {}
                });
                return originalSend.apply(xhr, arguments);
              };

              return xhr;
            };
          }

          var originalOpen = window.open;
          window.open = function(url, target, features) {
            try {
              console.log('[NCUP window.open intercepted]', url, target, features);
            } catch (e) {}

            if (originalOpen) {
              return originalOpen.apply(window, arguments);
            }
            return null;
          };
        })();
      ''',
    );
  }

  Future<void> _installLocalStorageHook(
      InAppWebViewController controller) async {
    await _safeEvaluateJavascript(
      controller,
      debugName: 'installLocalStorageHook',
      source: r'''
        (function() {
          if (window.__ncupLocalStorageHookInstalled) return;
          window.__ncupLocalStorageHookInstalled = true;

          try {
            var originalSetItem = window.localStorage.setItem;
            window.localStorage.setItem = function(key, value) {
              try {
                if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
                  window.flutter_inappwebview.callHandler('NcupLocalStorageSetItem', {
                    key: String(key),
                    value: String(value)
                  });
                }
              } catch (e) {
                console.log('Ncup localStorage hook error', e);
              }
              return originalSetItem.apply(this, arguments);
            };
          } catch (e) {
            console.log('Ncup localStorage hook init error', e);
          }
        })();
      ''',
    );
  }

  Future<void> _safeInstallAll(
      InAppWebViewController? controller, {
        required String label,
      }) async {
    if (controller == null) return;
    if (!mounted) return;
    if (!RevieraDeviceProfileInstance.revieraCasher) {
      print('WERLOG: safeInstallAll skipped ($label) because fpscashier=false');
      return;
    }

    try {
      await _installJsErrorLogger(controller);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      await _installPostMessageBridge(controller, label: label);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      await _installCheckoutInterceptor(controller);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      await _installLocalStorageHook(controller);
    } catch (e) {
      print('WERLOG: safeInstallAll error label=$label error=$e');
    }
  }

  void _scheduleSafeInstall(
      InAppWebViewController controller, {
        required String label,
      }) {
    if (label == 'popup') {
      _popupInstallTimer?.cancel();
      _popupInstallTimer =
          Timer(const Duration(milliseconds: 450), () async {
            if (!mounted) return;
            await _safeInstallAll(controller, label: label);
          });
    } else {
      _parentInstallTimer?.cancel();
      _parentInstallTimer =
          Timer(const Duration(milliseconds: 250), () async {
            if (!mounted) return;
            await _safeInstallAll(controller, label: label);
          });
    }
  }

  Map<String, dynamic>? _tryDecodeMap(dynamic value) {
    try {
      if (value == null) return null;
      if (value is Map) {
        return Map<String, dynamic>.from(value);
      }
      if (value is String) {
        final String trimmed = value.trim();
        if (trimmed.isEmpty) return null;
        final dynamic decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _openExternalForJsonNewTab(Uri uri) async {
    if (_isAboutBlankUri(uri)) return false;

    final String url = uri.toString();

    if (_handledNewTabUrls.contains(url)) {
      print('WERLOG: duplicate JSON newTab ignored url=$url');
      return true;
    }

    _handledNewTabUrls.add(url);

    if (_isOpeningExternalNewTab) {
      print('WERLOG: external newTab already opening, ignored url=$url');
      return false;
    }

    _isOpeningExternalNewTab = true;

    try {
      final bool launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      print('WERLOG: JSON newTab external launched=$launched url=$url');
      return launched;
    } catch (e) {
      print('WERLOG: JSON newTab external error=$e url=$url');
      return false;
    } finally {
      Future<void>.delayed(const Duration(seconds: 2), () {
        _isOpeningExternalNewTab = false;
      });
    }
  }

  Future<bool> _handleCheckoutAction(dynamic rawPayload) async {
    try {
      Map<String, dynamic>? data = _tryDecodeMap(rawPayload);
      if (data == null) return false;

      if (data.containsKey('savedata')) {
        final Map<String, dynamic>? savedataMap =
        _tryDecodeMap(data['savedata']);
        if (savedataMap != null) {
          data = savedataMap;
        }
      }

      if (data.containsKey('data')) {
        final Map<String, dynamic>? dataMap = _tryDecodeMap(data['data']);
        if (dataMap != null &&
            dataMap['type']?.toString() == 'newTab' &&
            (dataMap['url']?.toString() ?? '').isNotEmpty) {
          data = dataMap;
        }
      }

      if (data.containsKey('content')) {
        final Map<String, dynamic>? contentMap =
        _tryDecodeMap(data['content']);
        if (contentMap != null &&
            contentMap['type']?.toString() == 'newTab' &&
            (contentMap['url']?.toString() ?? '').isNotEmpty) {
          data = contentMap;
        }
      }

      final String type = data['type']?.toString() ?? '';
      final String url = data['url']?.toString() ?? '';

      if (type == 'newTab' && url.isNotEmpty) {
        final Uri? uri = Uri.tryParse(url);
        if (uri == null || _isAboutBlankUri(uri)) {
          print('WERLOG: invalid JSON newTab uri=$url');
          return false;
        }

        if (RevieraIsOneLinkUrl(uri)) {
          RevieraLoggerService().RevieraLogInfo(
              'OneLink newTab detected, loading in WebView: $url');
          RevieraNavigateToUri(url);
          return true;
        }

        print('WERLOG: handle JSON newTab url=$url');
        await _openExternalForJsonNewTab(uri);
        return true;
      }

      return false;
    } catch (e) {
      print('WERLOG: handleCheckoutAction error: $e');
      return false;
    }
  }

  Future<bool> _onCreateWindowHandler(
      InAppWebViewController controller,
      CreateWindowAction request,
      ) async {
    final Uri? revieraUri = request.request.url;
    final String urlString = revieraUri?.toString() ?? '';

    print(
      'WERLOG: MAIN onCreateWindow '
          'windowId=${request.windowId} '
          'url=$urlString '
          'isDialog=${request.isDialog} '
          'hasGesture=${request.hasGesture}',
    );

    if (revieraUri != null) {
      _currentUrl = revieraUri.toString();
      await _updateBackButtonVisibility();

      if (RevieraIsOneLinkUrl(revieraUri)) {
        RevieraLoggerService().RevieraLogInfo(
            'OneLink onCreateWindow: loading in main WebView: $revieraUri');
        await controller.loadUrl(
          urlRequest: URLRequest(url: WebUri(revieraUri.toString())),
        );
        return false;
      }

      if (_isGoogleUrl(revieraUri)) {}

      if (RevieraIsBankScheme(revieraUri) ||
          ((revieraUri.scheme == 'http' || revieraUri.scheme == 'https') &&
              RevieraIsBankDomain(revieraUri))) {
        await RevieraOpenBank(revieraUri);
        return false;
      }

      if (RevieraIsBareEmail(revieraUri)) {
        final Uri revieraMailto = RevieraToMailto(revieraUri);
        await RevieraOpenMailExternal(revieraMailto);
        return false;
      }

      final String revieraScheme = revieraUri.scheme.toLowerCase();

      if (revieraScheme == 'mailto') {
        await RevieraOpenMailExternal(revieraUri);
        return false;
      }

      if (revieraScheme == 'tel') {
        await launchUrl(revieraUri, mode: LaunchMode.externalApplication);
        return false;
      }

      final String host = revieraUri.host.toLowerCase();
      final bool revieraIsSocial = host.endsWith('facebook.com') ||
          host.endsWith('instagram.com') ||
          host.endsWith('twitter.com') ||
          host.endsWith('x.com');

      if (revieraIsSocial) {
        await RevieraOpenExternal(revieraUri);
        return false;
      }

      if (RevieraIsPlatformLink(revieraUri)) {
        final Uri revieraWebUri = RevieraHttpizePlatformUri(revieraUri);
        await RevieraOpenExternal(revieraWebUri);
        return false;
      }
    }

    if (!mounted) return false;

    setState(() {
      _popupCreateAction = request;
      _popupUrl = urlString.isNotEmpty && !_isAboutBlankUrl(urlString)
          ? urlString
          : null;
      _popupCurrentUrl = _popupUrl;
      _isPopupVisible = true;
      _popupCanGoBack = false;
    });

    return true;
  }

  Future<bool> _onPopupCreateWindowHandler(
      InAppWebViewController controller,
      CreateWindowAction createWindowAction,
      ) async {
    final Uri? uri = createWindowAction.request.url;
    final String urlString = uri?.toString() ?? '';

    print(
      'WERLOG: POPUP onCreateWindow '
          'windowId=${createWindowAction.windowId} '
          'url=$urlString',
    );

    if (uri != null && RevieraIsOneLinkUrl(uri)) {
      RevieraLoggerService().RevieraLogInfo(
          'OneLink popup onCreateWindow: loading in popup WebView: $uri');
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(uri.toString())),
      );
      return false;
    }

    if (!mounted) return false;

    if (createWindowAction.windowId != null) {
      setState(() {
        _popupCreateAction = createWindowAction;
        _popupUrl = urlString.isNotEmpty && !_isAboutBlankUrl(urlString)
            ? urlString
            : _popupUrl;
        _popupCurrentUrl = _popupUrl;
        _isPopupVisible = true;
      });
      return true;
    }

    if (urlString.isNotEmpty && !_isAboutBlankUrl(urlString)) {
      try {
        await controller.loadUrl(
          urlRequest: URLRequest(url: WebUri(urlString)),
        );
      } catch (e) {
        print('WERLOG: popup inner window.open load error: $e url=$urlString');
      }
    }

    return false;
  }

  void _closePopup() {
    setState(() {
      _isPopupVisible = false;
      _popupUrl = null;
      _popupCurrentUrl = null;
      _popupCreateAction = null;
      _popupCanGoBack = false;
      RevieraPopupWebViewController = null;
    });
  }

  Future<void> _closePopupAndNotifyParent({
    String reason = 'closed_by_user',
  }) async {
    try {
      await RevieraWebViewController?.evaluateJavascript(
        source: '''
          try {
            window.dispatchEvent(new MessageEvent('message', {
              data: ${jsonEncode({
          'type': 'ncup_popup_closed',
          'reason': reason,
        })},
              origin: window.location.origin
            }));
          } catch(e) {
            console.log('ncup popup close notify failed', e);
          }
        ''',
      );
    } catch (e) {
      print('WERLOG: closePopup notify parent error: $e');
    }
    _closePopup();
  }

  Future<void> _refreshPopupCanGoBack() async {
    final InAppWebViewController? c = RevieraPopupWebViewController;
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
    } catch (e) {
      print('WERLOG: _refreshPopupCanGoBack error: $e');
    }
  }

  Future<void> _handlePopupBackPressed() async {
    final InAppWebViewController? c = RevieraPopupWebViewController;
    if (c == null) {
      _closePopup();
      return;
    }
    try {
      if (await c.canGoBack()) {
        await c.goBack();
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          _refreshPopupCanGoBack();
        });
      } else {
        await _closePopupAndNotifyParent(reason: 'popup_back_no_history');
      }
    } catch (e) {
      print('WERLOG: _handlePopupBackPressed error: $e');
      _closePopup();
    }
  }

  bool _isCurrentPopupInWhitelist() {
    if (!_isPopupVisible) return false;
    final String popupUrlForCheck = _popupCurrentUrl ?? _popupUrl ?? '';
    return _matchesButtonWhitelist(popupUrlForCheck);
  }

  Widget _buildPopupWebView() {
    final bool popupInWhitelist = _isCurrentPopupInWhitelist();

    final bool showBackArrow = !popupInWhitelist && _popupCanGoBack;
    final bool showCloseButton = !popupInWhitelist && !_popupCanGoBack;

    return Positioned.fill(
      child: Container(
        color: Colors.black.withOpacity(0.96),
        child: Column(
          children: [
            if (!popupInWhitelist) ...[
              SafeArea(
                bottom: false,
                child: Container(
                  color: Colors.black,
                  child: Row(
                    children: [
                      if (showBackArrow)
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: _handlePopupBackPressed,
                        )
                      else if (showCloseButton)
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.white),
                          onPressed: () {
                            _closePopupAndNotifyParent(reason: 'close_button');
                          },
                        ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1, color: Colors.white24),
            ],
            Expanded(
              child: InAppWebView(
                windowId: _popupCreateAction?.windowId,
                initialUrlRequest:
                (_popupCreateAction?.windowId == null) && _popupUrl != null
                    ? URLRequest(url: WebUri(_popupUrl!))
                    : null,
                initialSettings: _popupWebViewSettings(),
                onWebViewCreated:
                    (InAppWebViewController popupController) async {
                  RevieraPopupWebViewController = popupController;

                  print(
                    'WERLOG: popup created '
                        'windowId=${_popupCreateAction?.windowId} '
                        'initialUrl=${_popupUrl ?? _popupCreateAction?.request.url}',
                  );

                  final String popupInitUrl =
                      _popupUrl ?? _popupCreateAction?.request.url?.toString() ?? '';
                  if (popupInitUrl.isNotEmpty) {
                    final Uri? popupUri = Uri.tryParse(popupInitUrl);
                    if (popupUri != null && _isGoogleUrl(popupUri)) {
                      await _applyGoogleUserAgentForPopup();
                    }
                  }

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupLocalStorageSetItem',
                    callback: (List<dynamic> args) async {
                      try {
                        if (args.isEmpty) return null;
                        final dynamic raw = args.first;
                        if (raw is Map) {
                          final String key = raw['key']?.toString() ?? '';
                          final String value = raw['value']?.toString() ?? '';
                          if (key.isNotEmpty) {
                            final SharedPreferences prefs =
                            await SharedPreferences.getInstance();
                            await prefs.setString(key, value);
                            RevieraLoggerService().RevieraLogInfo(
                                'NcupLocalStorageSetItem (popup): saved key="$key" len=${value.length}');
                          }
                        }
                      } catch (e, st) {
                        RevieraLoggerService().RevieraLogError(
                            'NcupLocalStorageSetItem popup handler error: $e\n$st');
                      }
                      return null;
                    },
                  );

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupCheckoutAction',
                    callback: (List<dynamic> args) async {
                      print('WERLOG: POPUP NcupCheckoutAction args=$args');
                      if (args.isNotEmpty) {
                        await _handleCheckoutAction(args.first);
                      }
                      return null;
                    },
                  );

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupPostMessage',
                    callback: (List<dynamic> args) async {
                      try {
                        if (args.isEmpty) return null;
                        final dynamic first = args.first;
                        final dynamic dataToHandle = (first is Map && first['data'] != null)
                            ? first['data']
                            : first;
                        await _handleCheckoutAction(dataToHandle);
                      } catch (e) {
                        print('WERLOG: POPUP NcupPostMessage handler error: $e');
                      }
                      return null;
                    },
                  );

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupJSLogger',
                    callback: (List<dynamic> args) {
                      print('WERLOG: POPUP JS error payload: $args');
                      return null;
                    },
                  );
                },
                onPermissionRequest: (controller, request) async {
                  return PermissionResponse(
                    resources: request.resources,
                    action: PermissionResponseAction.GRANT,
                  );
                },
                onLoadStart: (controller, uri) async {
                  print('WERLOG: popup onLoadStart url=$uri');
                  if (uri != null && !_isAboutBlankUri(uri)) {
                    if (_isGoogleUrl(uri)) {
                      await _applyGoogleUserAgentForPopup();
                    }

                    if (mounted) {
                      setState(() {
                        _popupCurrentUrl = uri.toString();
                        if (_backButtonHiddenAfterTap) {
                          _backButtonHiddenAfterTap = false;
                        }
                      });
                    }
                  }
                  _refreshPopupCanGoBack();
                },
                onLoadStop: (controller, uri) async {
                  print('WERLOG: popup onLoadStop url=$uri');
                  if (uri != null && !_isAboutBlankUri(uri)) {
                    if (mounted) {
                      setState(() {
                        _popupCurrentUrl = uri.toString();
                      });
                    }
                  }
                  if (!_isAboutBlankUri(uri)) {
                    _scheduleSafeInstall(controller, label: 'popup');
                  }
                  _refreshPopupCanGoBack();
                },
                onUpdateVisitedHistory: (controller, url, isReload) async {
                  if (url != null && !_isAboutBlankUri(url)) {
                    if (mounted) {
                      setState(() {
                        _popupCurrentUrl = url.toString();
                        if (_backButtonHiddenAfterTap) {
                          _backButtonHiddenAfterTap = false;
                        }
                      });
                    }
                  }
                  _refreshPopupCanGoBack();
                },
                onCreateWindow: _onPopupCreateWindowHandler,
                shouldOverrideUrlLoading: (
                    InAppWebViewController controller,
                    NavigationAction navigationAction,
                    ) async {
                  final Uri? uri = navigationAction.request.url;
                  if (uri == null) {
                    return NavigationActionPolicy.ALLOW;
                  }

                  if (_isAboutBlankUri(uri)) {
                    return NavigationActionPolicy.ALLOW;
                  }

                  if (RevieraIsOneLinkUrl(uri)) {
                    RevieraLoggerService().RevieraLogInfo(
                        'OneLink popup shouldOverride: ALLOW in popup: $uri');
                    return NavigationActionPolicy.ALLOW;
                  }

                  if (_isGoogleUrl(uri)) {
                    await _applyGoogleUserAgentForPopup();
                    return NavigationActionPolicy.ALLOW;
                  }

                  final String scheme = uri.scheme.toLowerCase();

                  if (RevieraIsBareEmail(uri)) {
                    final Uri mailto = RevieraToMailto(uri);
                    await RevieraOpenMailExternal(mailto);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme == 'mailto') {
                    await RevieraOpenMailExternal(uri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme == 'tel') {
                    await launchUrl(uri,
                        mode: LaunchMode.externalApplication);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (RevieraIsBankScheme(uri) ||
                      ((scheme == 'http' || scheme == 'https') &&
                          RevieraIsBankDomain(uri))) {
                    await RevieraOpenBank(uri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme != 'http' && scheme != 'https') {
                    print(
                      'WERLOG: popup blocked non-http/https scheme=$scheme url=$uri',
                    );
                    return NavigationActionPolicy.CANCEL;
                  }

                  return NavigationActionPolicy.ALLOW;
                },
                onCloseWindow: (controller) {
                  print('WERLOG: popup onCloseWindow');
                  _closePopup();
                },
                onLoadError: (controller, uri, code, message) async {
                  print(
                    'WERLOG: popup onLoadError url=$uri code=$code msg=$message',
                  );
                },
                onReceivedError: (controller, request, error) async {
                  print(
                    'WERLOG: popup onReceivedError '
                        'url=${request.url} '
                        'type=${error.type} '
                        'desc=${error.description}',
                  );
                },
                onReceivedHttpError:
                    (controller, request, errorResponse) async {
                  print(
                    'WERLOG: popup onReceivedHttpError '
                        'url=${request.url} '
                        'status=${errorResponse.statusCode} '
                        'reason=${errorResponse.reasonPhrase}',
                  );
                },
                onConsoleMessage: (controller, consoleMessage) {
                  print(
                    'WERLOG: popup console: '
                        '${consoleMessage.messageLevel} ${consoleMessage.message}',
                  );
                },
                onDownloadStartRequest: (controller, req) async {
                  print(
                      'WERLOG: popup download for url=${req.url}, opening external');
                  await RevieraOpenExternal(req.url);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    RevieraBindNotificationTap();

    final Color bgColor =
    _safeAreaEnabled ? _safeAreaBackgroundColor : Colors.black;

    final Widget webView = Stack(
      children: <Widget>[
        if (RevieraCoverVisible)
          const Center(child: RivieraLoader())
        else
          Container(
            color: bgColor,
            child: Stack(
              children: <Widget>[
                InAppWebView(
                  key: ValueKey<int>(RevieraWebViewKeyCounter),
                  initialSettings: _mainWebViewSettings(),
                  initialUrlRequest: URLRequest(
                    url: WebUri(RevieraHomeUrl),
                  ),
                  onWebViewCreated:
                      (InAppWebViewController controller) async {
                    RevieraWebViewController = controller;
                    _currentUrl = RevieraHomeUrl;

                    RevieraBosunInstance ??= RevieraBosunViewModel(
                      RevieraDeviceProfileInstance: RevieraDeviceProfileInstance,
                      RevieraAnalyticsSpyInstance: RevieraAnalyticsSpyInstance,
                    );

                    RevieraCourier ??= RevieraCourierService(
                      RevieraBosun: RevieraBosunInstance!,
                      RevieraGetWebViewController: () => RevieraWebViewController,
                    );

                    try {
                      final ua = await controller.evaluateJavascript(
                        source: "navigator.userAgent",
                      );
                      if (ua is String && ua.trim().isNotEmpty) {
                        _baseUserAgent = ua.trim();
                        _currentUserAgent = _baseUserAgent!;
                        RevieraDeviceProfileInstance.RevieraBaseUserAgent =
                            _baseUserAgent;
                        RevieraLoggerService().RevieraLogInfo(
                            'Initial WebView User-Agent: $_baseUserAgent');
                        print(
                            '[UA] INITIAL WEBVIEW USER AGENT: $_baseUserAgent');
                      }
                    } catch (e) {
                      RevieraLoggerService().RevieraLogWarn(
                          'Failed to read navigator.userAgent on create: $e');
                    }

                    await _applyNormalUserAgentIfNeeded();

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupLocalStorageSetItem',
                      callback: (List<dynamic> args) async {
                        try {
                          if (args.isEmpty) return null;
                          final dynamic raw = args.first;
                          if (raw is Map) {
                            final String key =
                                raw['key']?.toString() ?? '';
                            final String value =
                                raw['value']?.toString() ?? '';
                            if (key.isNotEmpty) {
                              final SharedPreferences prefs =
                              await SharedPreferences.getInstance();
                              await prefs.setString(key, value);
                              RevieraLoggerService().RevieraLogInfo(
                                  'NcupLocalStorageSetItem (main): saved key="$key" len=${value.length}');
                            }
                          }
                        } catch (e, st) {
                          RevieraLoggerService().RevieraLogError(
                              'NcupLocalStorageSetItem main handler error: $e\n$st');
                        }
                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'onServerResponse',
                      callback: (List<dynamic> args) async {
                        if (args.isEmpty) return null;

                        print("Get Data server $args");

                        try {
                          dynamic first = args[0];

                          if (first is List && first.isNotEmpty) {
                            first = first.first;
                          }

                          final bool handled =
                          await _handleCheckoutAction(first);
                          if (handled) {}

                          if (first is Map) {
                            final Map<dynamic, dynamic> root = first;

                            if (root['savedata'] != null) {
                              RevieraHandleServerSavedata(
                                  root['savedata'].toString());
                              await _handleCheckoutAction(root['savedata']);
                            }

                            _updateExtraDataFromServerPayload(root);
                            _updateSafeAreaFromServerPayload(root);
                            await _updateUserAgentFromServerPayload(root);

                            await _applyNormalUserAgentIfNeeded();

                            try {
                              if (!_loadedJsExecutedOnce) {
                                final dynamic adataRaw = root['adata'];
                                if (adataRaw is Map) {
                                  final Map adata = adataRaw;
                                  final dynamic loadedJsRaw =
                                  adata['loadedjs'];
                                  if (loadedJsRaw != null) {
                                    final String loadedJs =
                                    loadedJsRaw.toString().trim();
                                    if (loadedJs.isNotEmpty) {
                                      _pendingLoadedJs = loadedJs;
                                      RevieraLoggerService().RevieraLogInfo(
                                        'loadedjs received, will execute ONCE after 6 seconds',
                                      );

                                      Future<void>.delayed(
                                        const Duration(seconds: 6),
                                            () async {
                                          if (!mounted) return;
                                          if (_loadedJsExecutedOnce) {
                                            RevieraLoggerService()
                                                .RevieraLogInfo(
                                                'Skipping loadedjs: already executed once');
                                            return;
                                          }
                                          if (RevieraWebViewController ==
                                              null) {
                                            RevieraLoggerService()
                                                .RevieraLogWarn(
                                                'Skipping loadedjs execution: controller is null');
                                            return;
                                          }
                                          final String? jsToRun =
                                              _pendingLoadedJs;
                                          if (jsToRun == null ||
                                              jsToRun.isEmpty) {
                                            return;
                                          }
                                          RevieraLoggerService().RevieraLogInfo(
                                              'Executing loadedjs from server payload (ONCE, delayed 6s)');
                                          try {
                                            await RevieraWebViewController
                                                ?.evaluateJavascript(
                                              source: jsToRun,
                                            );
                                            _loadedJsExecutedOnce = true;
                                          } catch (e, st) {
                                            RevieraLoggerService().RevieraLogError(
                                                'Error executing delayed loadedjs: $e\n$st');
                                          }
                                        },
                                      );
                                    }
                                  }
                                }
                              } else {
                                RevieraLoggerService().RevieraLogInfo(
                                    'loadedjs ignored: already executed once earlier');
                              }
                            } catch (e, st) {
                              RevieraLoggerService().RevieraLogError(
                                  'Error scheduling loadedjs: $e\n$st');
                            }
                          }
                        } catch (e, st) {
                          print('onServerResponse error: $e\n$st');
                        }

                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupCheckoutAction',
                      callback: (List<dynamic> args) async {
                        try {
                          print('WERLOG: MAIN NcupCheckoutAction args=$args');
                          if (args.isNotEmpty) {
                            await _handleCheckoutAction(args.first);
                          }
                        } catch (e) {
                          print(
                              'WERLOG: MAIN NcupCheckoutAction error: $e');
                        }
                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupJSLogger',
                      callback: (List<dynamic> args) {
                        try {
                          final dynamic payload =
                          args.isNotEmpty ? args.first : null;
                          print('WERLOG: MAIN JS error payload: $payload');
                        } catch (e) {
                          print('WERLOG: NcupJSLogger handler error: $e');
                        }
                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupPostMessage',
                      callback: (List<dynamic> args) async {
                        try {
                          if (args.isEmpty) return null;
                          final dynamic first = args.first;
                          final dynamic dataToHandle = (first is Map && first['data'] != null)
                              ? first['data']
                              : first;
                          await _handleCheckoutAction(dataToHandle);
                        } catch (e) {
                          print('WERLOG: MAIN NcupPostMessage handler error: $e');
                        }
                        return null;
                      },
                    );
                  },
                  onPermissionRequest: (controller, request) async {
                    return PermissionResponse(
                      resources: request.resources,
                      action: PermissionResponseAction.GRANT,
                    );
                  },
                  onLoadStart:
                      (InAppWebViewController controller, Uri? uri) async {
                    setState(() {
                      RevieraStartLoadTimestamp =
                          DateTime.now().millisecondsSinceEpoch;
                    });

                    final Uri? revieraViewUri = uri;
                    if (revieraViewUri != null) {
                      _currentUrl = revieraViewUri.toString();

                      await _switchUserAgentForUrl(revieraViewUri);

                      await _updateBackButtonVisibility();

                      if (RevieraIsBareEmail(revieraViewUri)) {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                        final Uri revieraMailto = RevieraToMailto(revieraViewUri);
                        await RevieraOpenMailExternal(revieraMailto);
                        return;
                      }

                      final String revieraScheme =
                      revieraViewUri.scheme.toLowerCase();

                      if (revieraScheme == 'mailto') {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                        await RevieraOpenMailExternal(revieraViewUri);
                        return;
                      }

                      if (RevieraIsBankScheme(revieraViewUri)) {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                        await RevieraOpenBank(revieraViewUri);
                        return;
                      }

                      if (revieraScheme != 'http' && revieraScheme != 'https') {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                      }
                    }
                  },
                  onLoadError: (
                      InAppWebViewController controller,
                      Uri? uri,
                      int code,
                      String message,
                      ) async {
                    final int revieraNow =
                        DateTime.now().millisecondsSinceEpoch;
                    final String revieraEvent =
                        'InAppWebViewError(code=$code, message=$message)';

                    await RevieraPostStat(
                      event: revieraEvent,
                      timeStart: revieraNow,
                      timeFinish: revieraNow,
                      url: uri?.toString() ?? '',
                      appSid: RevieraAnalyticsSpyInstance.RevieraAppsFlyerUid,
                      firstPageLoadTs: RevieraFirstPageTimestamp,
                    );
                  },
                  onReceivedError: (
                      InAppWebViewController controller,
                      WebResourceRequest request,
                      WebResourceError error,
                      ) async {
                    final int revieraNow =
                        DateTime.now().millisecondsSinceEpoch;
                    final String revieraDescription =
                    (error.description ?? '').toString();
                    final String revieraEvent =
                        'WebResourceError(code=$error, message=$revieraDescription)';

                    await RevieraPostStat(
                      event: revieraEvent,
                      timeStart: revieraNow,
                      timeFinish: revieraNow,
                      url: request.url?.toString() ?? '',
                      appSid: RevieraAnalyticsSpyInstance.RevieraAppsFlyerUid,
                      firstPageLoadTs: RevieraFirstPageTimestamp,
                    );
                  },
                  onLoadStop:
                      (InAppWebViewController controller, Uri? uri) async {
                    setState(() {
                      RevieraCurrentUrl = uri.toString();
                      _currentUrl = RevieraCurrentUrl;
                    });

                    if (uri != null) {
                      await _switchUserAgentForUrl(uri);
                    }

                    if (!_isAboutBlankUri(uri)) {
                      _scheduleSafeInstall(controller, label: 'parent');
                    }

                    await revieraDebugPrintCurrentUserAgent();

                    await _sendAllDataToPageTwice();
                    await _updateBackButtonVisibility();

                    Future<void>.delayed(
                      const Duration(seconds: 20),
                          () {
                        RevieraSendLoadedOnce(
                          url: RevieraCurrentUrl.toString(),
                          timestart: RevieraStartLoadTimestamp,
                        );
                      },
                    );
                  },
                  onUpdateVisitedHistory:
                      (controller, url, isReload) async {
                    if (url != null && !_isAboutBlankUri(url)) {
                      _currentUrl = url.toString();
                      await _updateBackButtonVisibility();
                      await _switchUserAgentForUrl(url);
                    }
                  },
                  shouldOverrideUrlLoading:
                      (InAppWebViewController controller,
                      NavigationAction action) async {
                    final Uri? revieraUri = action.request.url;
                    if (revieraUri == null) {
                      return NavigationActionPolicy.ALLOW;
                    }

                    _currentUrl = revieraUri.toString();
                    await _updateBackButtonVisibility();

                    if (_isAboutBlankUri(revieraUri)) {
                      return NavigationActionPolicy.ALLOW;
                    }

                    if (RevieraIsOneLinkUrl(revieraUri)) {
                      RevieraLoggerService().RevieraLogInfo(
                          'OneLink shouldOverride: ALLOW in WebView: $revieraUri');
                      return NavigationActionPolicy.ALLOW;
                    }

                    if (_isGoogleUrl(revieraUri)) {
                      _isCurrentlyOnGoogle = true;
                      await _applyGoogleUserAgent();
                      return NavigationActionPolicy.ALLOW;
                    } else {
                      if (_isCurrentlyOnGoogle) {
                        _isCurrentlyOnGoogle = false;
                      }
                      await _applyNormalUserAgentIfNeeded();
                    }

                    if (RevieraIsBareEmail(revieraUri)) {
                      final Uri revieraMailto = RevieraToMailto(revieraUri);
                      await RevieraOpenMailExternal(revieraMailto);
                      return NavigationActionPolicy.CANCEL;
                    }

                    final String revieraScheme = revieraUri.scheme.toLowerCase();

                    if (revieraScheme == 'mailto') {
                      await RevieraOpenMailExternal(revieraUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (RevieraIsBankScheme(revieraUri)) {
                      await RevieraOpenBank(revieraUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if ((revieraScheme == 'http' || revieraScheme == 'https') &&
                        RevieraIsBankDomain(revieraUri)) {
                      await RevieraOpenBank(revieraUri);

                      if (_isAdobeRedirect(revieraUri)) {
                        if (context.mounted) {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  RevieraAdobeRedirectScreen(uri: revieraUri),
                            ),
                          );
                        }
                        return NavigationActionPolicy.CANCEL;
                      }
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (revieraScheme == 'tel') {
                      await launchUrl(
                        revieraUri,
                        mode: LaunchMode.externalApplication,
                      );
                      return NavigationActionPolicy.CANCEL;
                    }

                    final String host = revieraUri.host.toLowerCase();
                    final bool revieraIsSocial =
                        host.endsWith('facebook.com') ||
                            host.endsWith('instagram.com') ||
                            host.endsWith('twitter.com') ||
                            host.endsWith('x.com');

                    if (revieraIsSocial) {
                      await RevieraOpenExternal(revieraUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (RevieraIsPlatformLink(revieraUri)) {
                      final Uri revieraWebUri =
                      RevieraHttpizePlatformUri(revieraUri);
                      await RevieraOpenExternal(revieraWebUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (revieraScheme != 'http' && revieraScheme != 'https') {
                      return NavigationActionPolicy.CANCEL;
                    }

                    return NavigationActionPolicy.ALLOW;
                  },
                  onCreateWindow: _onCreateWindowHandler,
                  onCloseWindow: (controller) {
                    print('WERLOG: MAIN onCloseWindow');
                  },
                  onDownloadStartRequest: (
                      InAppWebViewController controller,
                      DownloadStartRequest req,
                      ) async {
                    await RevieraOpenExternal(req.url);
                  },
                  onConsoleMessage: (controller, consoleMessage) {
                    print(
                      'WERLOG: MAIN console: '
                          '${consoleMessage.messageLevel} ${consoleMessage.message}',
                    );
                  },
                ),
                Visibility(
                  visible: !RevieraVeilVisible,
                  child: const Center(child: RivieraLoader()),
                ),
                if (_isPopupVisible &&
                    (_popupUrl != null || _popupCreateAction != null))
                  _buildPopupWebView(),
              ],
            ),
          ),
      ],
    );

    final bool popupInWhitelist = _isCurrentPopupInWhitelist();

    final bool whitelistMatch =
        (!_isPopupVisible && _showBackButton) || popupInWhitelist;

    final bool shouldShowTopBackBar =
        whitelistMatch && !_backButtonHiddenAfterTap;

    final Color topBarColor =
    _safeAreaEnabled ? _safeAreaBackgroundColor : Colors.black;

    final Widget topBackBar = shouldShowTopBackBar
        ? Container(
      color: topBarColor,
      padding: const EdgeInsets.only(left: 4, right: 4),
      height: 48,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: _handleBackButtonPressed,
          ),
        ],
      ),
    )
        : const SizedBox.shrink();

    final Widget fullScreen = Column(
      children: [
        topBackBar,
        Expanded(child: webView),
      ],
    );

    final Widget body = _safeAreaEnabled
        ? SafeArea(
      child: fullScreen,
    )
        : fullScreen;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: bgColor,
        body: SizedBox.expand(
          child: ColoredBox(
            color: bgColor,
            child: body,
          ),
        ),
      ),
    );
  }

  bool _isAdobeRedirect(Uri uri) {
    final String host = uri.host.toLowerCase();
    return host == 'c00.adobe.com';
  }
}

// ---------------------- Экран для c00.adobe.com ----------------------

class RevieraAdobeRedirectScreen extends StatelessWidget {
  final Uri uri;

  const RevieraAdobeRedirectScreen({super.key, required this.uri});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFF111111),
      body: Padding(
        padding: EdgeInsets.all(20),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                "Go to the App Store and download the app.",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                ),
              ),
              SizedBox(height: 24),
              SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// main()
// ============================================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp();
  FirebaseMessaging.onBackgroundMessage(RevieraFcmBackgroundHandler);

  if (Platform.isAndroid) {
    await InAppWebViewController.setWebContentsDebuggingEnabled(true);
  }

  tz_data.initializeTimeZones();

  runApp(
    const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: RevieraHall(),
    ),
  );
}