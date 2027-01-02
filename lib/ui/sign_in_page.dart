import 'package:material_ui/material_ui.dart';

import '../auth/session.dart';
import 'app_icons.dart';

class SignInPage extends StatelessWidget {
  const SignInPage({super.key, required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) {
    if (session.status == SessionStatus.starting) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final scheme = Theme.of(context).colorScheme;
    return _Centered(children: [
      Image.asset('assets/logo.png', width: 96, height: 96),
      const SizedBox(height: 16),
      Text('Super Note', style: Theme.of(context).textTheme.headlineMedium),
      const SizedBox(height: 8),
      Text('Chỉ tài khoản ${session.ownerLabel} dùng được app này.',
          textAlign: TextAlign.center),
      const SizedBox(height: 24),
      if (session.error != null) ...[
        Text(session.error!,
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.error)),
        const SizedBox(height: 16),
      ],
      if (session.canRetry) ...[
        FilledButton.icon(
          onPressed: session.start,
          icon: const Icon(AppIcons.arrowsClockwise),
          label: const Text('Thử lại'),
        ),
        const SizedBox(height: 8),
      ],
      FilledButton.icon(
        onPressed: session.busy ? null : session.signIn,
        icon: const Icon(AppIcons.signIn),
        label: Text(session.busy
            ? 'Đang chờ trình duyệt…'
            : 'Đăng nhập bằng Google'),
      ),
    ]);
  }
}

class SetupPage extends StatelessWidget {
  const SetupPage({super.key, required this.onDemo});
  final VoidCallback onDemo;

  @override
  Widget build(BuildContext context) => _Centered(children: [
        const Icon(AppIcons.gearSix, size: 64),
        const SizedBox(height: 16),
        Text('Chưa kết nối Google Drive',
            style: Theme.of(context).textTheme.headlineSmall,
            textAlign: TextAlign.center),
        const SizedBox(height: 8),
        const Text(
          'Bản build này chưa có email chủ và mã OAuth cho nền tảng này. '
          'Hãy điền config.json theo README rồi build lại.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton(
            onPressed: onDemo, child: const Text('Dùng thử với dữ liệu tạm')),
      ]);
}

class _Centered extends StatelessWidget {
  const _Centered({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                    mainAxisSize: MainAxisSize.min, children: children),
              ),
            ),
          ),
        ),
      );
}
