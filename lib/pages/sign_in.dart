import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:jadavil/services/auth_service.dart';
import 'package:jadavil/theme.dart';
import 'package:jadavil/widgets/linen_background.dart';

/// Google / Apple sign-in. Browsing needs no account; signing in lets
/// engagements earn points and puts the reader on the leaderboard.
/// The Apple button shows only on Apple platforms and the web (Apple's
/// guidelines; on Android it would need a Services ID).
class SignInPage extends StatefulWidget {
  const SignInPage({super.key});

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  bool _busy = false;

  bool get _guest => AuthService.instance.isGuest;

  bool get _showApple =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    final wasGuest = AuthService.instance.isGuest;
    try {
      await action();
      if (!mounted) return;
      final auth = AuthService.instance;
      if (wasGuest && !auth.isGuest && auth.signedIn) {
        final left = auth.guestPointsLeft;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(left == null
              ? 'Linked: your points are now on your account'
              : 'Signed in to your existing account. The guest\'s $left points stay with the guest.'),
        ));
      }
      if (auth.signedIn && !auth.isGuest || (!wasGuest && auth.isGuest)) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Sign-in failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_guest ? 'Link an account' : 'Sign in')),
      body: LinenBackground(
        child: Center(
          child: SingleChildScrollView(
           child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'جداول',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: kScriptFont,
                      fontSize: 40,
                      color: AppColors.primary,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _guest
                        ? 'You are a guest on this phone. Link Google to keep your '
                            '${AuthService.instance.user?.points ?? 0} points if you change '
                            'phones, and to join the leaderboard.'
                        : 'Sign in to earn points for marking relevance, verifying, '
                            'translating and adding sources, and to appear on the '
                            'leaderboard. Reading needs no account.',
                    key: const ValueKey('sign_in_intro'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.primary, fontSize: 15),
                  ),
                  const SizedBox(height: 32),
                  _AuthButton(
                    icon: Icons.g_mobiledata,
                    label: 'Continue with Google',
                    onPressed: _busy
                        ? null
                        : () => _run(AuthService.instance.signInWithGoogle),
                  ),
                  if (_showApple) ...[
                    const SizedBox(height: 12),
                    _AuthButton(
                      icon: Icons.apple,
                      label: 'Continue with Apple',
                      onPressed: _busy
                          ? null
                          : () => _run(AuthService.instance.signInWithApple),
                    ),
                  ],
                  if (!_guest) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      key: const ValueKey('sign_in_guest'),
                      onPressed: _busy ? null : () => _run(AuthService.instance.signInAsGuest),
                      icon: const Icon(Icons.person_outline),
                      label: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('Continue as a guest', style: TextStyle(fontSize: 15)),
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'A guest earns points on this phone only (lost if the app is '
                      'removed) and is not on the leaderboard. Link Google any time to keep them.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12),
                    ),
                  ],
                  if (_busy) ...[
                    const SizedBox(height: 24),
                    const Center(child: CircularProgressIndicator()),
                  ],
                  const SizedBox(height: 24),
                  const Text(
                    'Your account is shared with Lisanish. Jadavil keeps only '
                    'your name, email, points and the public alias you choose.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.onSurfaceMuted, fontSize: 12),
                  ),
                ],
              ),
            ),
           ),
          ),
        ),
      ),
    );
  }
}

class _AuthButton extends StatelessWidget {
  const _AuthButton({required this.icon, required this.label, required this.onPressed});

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return ElevatedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 22),
      label: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(label, style: const TextStyle(fontSize: 15)),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }
}
