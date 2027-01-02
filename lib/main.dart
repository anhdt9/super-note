import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'auth/create_auth.dart';
import 'auth/google_auth.dart';
import 'auth/session.dart';
import 'config.dart';
import 'data/bot_token_store.dart';
import 'data/cached_store.dart';
import 'data/demo_store.dart';
import 'data/drive_store.dart';
import 'data/note_store.dart';
import 'data/telegram_import.dart';
import 'data/telegram_sync.dart';
import 'platform/audio_player.dart';
import 'platform/file_actions.dart';
import 'platform/snapshot.dart';
import 'prefs.dart';
import 'ui/home_page.dart';
import 'ui/lock_gate.dart';
import 'ui/sign_in_page.dart';
import 'ui/telegram_theme.dart';
import 'ui/tg_effects.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Prefs.load();
  // Chuột phải mở menu của app thay vì menu trình duyệt.
  if (kIsWeb) BrowserContextMenu.disableContextMenu();
  runApp(const SuperNoteApp());
}

class SuperNoteApp extends StatelessWidget {
  const SuperNoteApp({super.key, this.home});
  final Widget? home;

  @override
  Widget build(BuildContext context) => ThemeReveal(
          child: ListenableBuilder(
        listenable: Prefs.instance,
        builder: (context, _) => MaterialApp(
          title: 'Super Note',
          debugShowCheckedModeBanner: false,
          locale: const Locale('vi'),
          supportedLocales: const [Locale('vi')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: telegramTheme(Brightness.light),
          darkTheme: telegramTheme(Brightness.dark),
          themeMode: Prefs.instance.themeMode,
          // Vòng tròn của ThemeReveal đã lo phần chuyển màu.
          themeAnimationDuration: Duration.zero,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(
                    MediaQuery.textScalerOf(context).scale(1) *
                        Prefs.instance.textScale)),
            child: LockGate(child: child!),
          ),
          home: home ?? const Gate(),
        ),
      ));
}

/// Chọn màn hình theo trạng thái phiên.
class Gate extends StatefulWidget {
  const Gate({super.key});

  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  Session? _session;
  late final CachedStore _store;
  NoteStore? _demo;

  /// Chỉ máy tính mới nhận tin: một bot chỉ cho một nơi lấy tin cùng lúc.
  TelegramSync? _sync;

  @override
  void initState() {
    super.initState();
    if (!AppConfig.isConfigured) return;
    final auth = createGoogleAuth();
    final drive =
        DriveStore(AuthorizedClient(auth), accessToken: auth.accessToken);
    // Mỗi tài khoản một bản sao riêng trên máy.
    final account = AppConfig.ownerId;
    final store = _store = CachedStore(drive, DeviceSnapshot(account));
    late final Session session;
    session = Session(
        auth: auth,
        fetchEmail: drive.email,
        wasVerified: () => Prefs.instance.verified == account,
        onVerified: (ok) {
          Prefs.instance.verified = ok ? account : '';
          if (ok) Prefs.instance.account = session.email!;
        });
    session.start();
    _session = session;
    if (!kIsWeb &&
        const {TargetPlatform.windows, TargetPlatform.macOS}
            .contains(defaultTargetPlatform)) {
      _sync = TelegramSync(store, const BotTokenStore(),
          skipped: Prefs.instance.telegramSkipped,
          onSkipped: Prefs.instance.setTelegramSkipped);
      session.addListener(_resumeSync);
      _resumeSync();
    }
    LockGate.onForgot = () => _signOut(session);
  }

  void _resumeSync() {
    if (_session?.status == SessionStatus.signedIn) _sync?.resume();
  }

  @override
  void dispose() {
    _session?.removeListener(_resumeSync);
    _sync?.dispose();
    super.dispose();
  }

  Future<void> _signOut(Session session) async {
    AudioController.instance.stop();
    TelegramImport.current?.stop();
    TelegramImport.current = null;
    await _sync?.disconnect();
    await session.signOut();
    // Màn hình chính đóng lại thì còn lưu bản nháp; chờ xong rồi mới xóa.
    await WidgetsBinding.instance.endOfFrame
        .timeout(const Duration(seconds: 1), onTimeout: () {});
    await _store.wipe();
    await Prefs.instance.clearPrivate();
    await clearLocalFiles();
  }

  @override
  Widget build(BuildContext context) {
    final demo = _demo;
    if (demo != null) {
      return HomePage(
        store: demo,
        account: 'Dùng thử: dữ liệu mất khi đóng app',
        onExpired: () {},
        onSignOut: () async => setState(() => _demo = null),
      );
    }
    void startDemo() => setState(() => _demo = DemoStore());
    final session = _session;
    if (session == null) return SetupPage(onDemo: startDemo);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final signedIn = session.status == SessionStatus.signedIn;
        // Hết hạn: phủ màn hình đăng nhập lên trên để giữ nguyên việc đang làm.
        final keepHome = signedIn || session.status == SessionStatus.expired;
        return Stack(children: [
          if (keepHome)
            HomePage(
              key: const ValueKey('home'),
              store: _store,
              sync: _sync,
              account: session.email ??
                  (AppConfig.ownerEmail.isEmpty
                      ? Prefs.instance.account
                      : AppConfig.ownerEmail),
              onExpired: session.markExpired,
              onSignOut: () => _signOut(session),
            ),
          if (!signedIn) SignInPage(session: session),
        ]);
      },
    );
  }
}
