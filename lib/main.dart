import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'auth/create_auth.dart';
import 'auth/google_auth.dart';
import 'auth/session.dart';
import 'config.dart';
import 'data/demo_store.dart';
import 'data/drive_store.dart';
import 'data/note_store.dart';
import 'data/telegram_import.dart';
import 'platform/audio_player.dart';
import 'platform/file_actions.dart';
import 'prefs.dart';
import 'ui/home_page.dart';
import 'ui/lock_gate.dart';
import 'ui/sign_in_page.dart';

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

  static ThemeData _theme(Brightness brightness) => ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: Prefs.accents[Prefs.instance.accentIndex],
            brightness: brightness),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Prefs.instance,
        builder: (context, _) => MaterialApp(
          title: 'Super Note',
          debugShowCheckedModeBanner: false,
          theme: _theme(Brightness.light),
          darkTheme: _theme(Brightness.dark),
          themeMode: Prefs.instance.themeMode,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(
                    MediaQuery.textScalerOf(context).scale(1) *
                        Prefs.instance.textScale)),
            child: LockGate(child: child!),
          ),
          home: home ?? const Gate(),
        ),
      );
}

/// Chọn màn hình theo trạng thái phiên.
class Gate extends StatefulWidget {
  const Gate({super.key});

  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  Session? _session;
  late final NoteStore _store;
  NoteStore? _demo;

  @override
  void initState() {
    super.initState();
    if (!AppConfig.isConfigured) return;
    final auth = createGoogleAuth();
    final store = DriveStore(AuthorizedClient(auth), accessToken: auth.accessToken);
    _store = store;
    final session = Session(auth: auth, fetchEmail: store.email)..start();
    _session = session;
    LockGate.onForgot = () => _signOut(session);
  }

  Future<void> _signOut(Session session) async {
    AudioController.instance.stop();
    TelegramImport.current?.stop();
    TelegramImport.current = null;
    await session.signOut();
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
              account: AppConfig.ownerEmail,
              onExpired: session.markExpired,
              onSignOut: () => _signOut(session),
            ),
          if (!signedIn) SignInPage(session: session),
        ]);
      },
    );
  }
}
