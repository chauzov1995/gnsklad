import 'package:flutter/material.dart';

import 'factory_api.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.onContinue});

  final Future<void> Function(String login) onContinue;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _login = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _focus.dispose();
    _login.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final login = _login.text.trim();
    if (login.isEmpty) {
      _focus.requestFocus();
      setState(() => _error = 'Введи логин');
      return;
    }
    _focus.unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onContinue(login);
    } catch (e) {
      if (!mounted) return;
      _error = e is FactoryException
          ? e.message
          : 'Не удалось войти. Повтори попытку в сети фабрики.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: Colors.white,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.center,
            colors: [
              Color.alphaBlend(
                  colors.primary.withValues(alpha: .055), Colors.white),
              Colors.white,
            ],
          ),
        ),
        child: CustomPaint(
          painter: _ParcelPattern(colors.primary),
          child: SafeArea(
            minimum: const EdgeInsets.symmetric(horizontal: 24),
            child: LayoutBuilder(builder: (context, bounds) {
              final compact = bounds.maxHeight < 460;
              return SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bounds.maxHeight),
                  child: Center(
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 384),
                      padding:
                          EdgeInsets.only(top: 20, bottom: compact ? 20 : 64),
                      child: _form(bounds, compact),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _form(BoxConstraints bounds, bool compact) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(16);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (bounds.maxHeight >= 330) ...[
          // The launcher asset includes transparent adaptive-icon margins.
          Center(
            child: ClipRect(
              child: Align(
                widthFactor: .6,
                heightFactor: .5,
                child: Image.asset('assets/icon/icon.png',
                    width: compact ? 124 : 204,
                    height: compact ? 124 : 204,
                    excludeFromSemantics: true),
              ),
            ),
          ),
          SizedBox(height: compact ? 22 : 40),
        ],
        Text(
          'Введи свой логин',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: const Color(0xFF1E2026),
            fontSize: bounds.maxWidth < 300 ? 25 : 28,
            height: 1.2,
            letterSpacing: -.7,
            fontWeight: FontWeight.w700,
          ),
        ),
        SizedBox(height: compact ? 18 : 28),
        Semantics(
          label: 'Логин',
          child: TextField(
            controller: _login,
            focusNode: _focus,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            style: const TextStyle(fontSize: 19),
            onSubmitted: (_) => _submit(),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              prefixIcon: const Icon(Icons.person_outline_rounded, size: 26),
              prefixIconConstraints: const BoxConstraints(minWidth: 56),
              contentPadding:
                  const EdgeInsets.symmetric(vertical: 18, horizontal: 16),
              border: OutlineInputBorder(borderRadius: radius),
              enabledBorder: OutlineInputBorder(
                borderRadius: radius,
                borderSide: const BorderSide(color: Color(0xFFCED1D9)),
              ),
              errorText: _error,
              errorMaxLines: 5,
            ),
          ),
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: _busy ? null : _submit,
          style: FilledButton.styleFrom(
            foregroundColor: Colors.white,
            disabledBackgroundColor: theme.colorScheme.primary,
            minimumSize: const Size.fromHeight(58),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: radius),
            textStyle: theme.textTheme.titleMedium!
                .copyWith(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          child: _busy
              ? const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2.5,
                      semanticsLabel: 'Вход'),
                )
              : const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                        child: Text('Продолжить', textAlign: TextAlign.center)),
                    SizedBox(width: 10),
                    Icon(Icons.arrow_forward_rounded, size: 22),
                  ],
                ),
        ),
      ],
    );
  }
}

class _ParcelPattern extends CustomPainter {
  const _ParcelPattern(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.height < 550) return;
    final unit = (size.width / 7).clamp(40.0, 68.0);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = color.withValues(alpha: .105)
      ..strokeWidth = 1 / unit;
    final parcel = Path()
      ..moveTo(0, -1)
      ..lineTo(.86, -.5)
      ..lineTo(.86, .5)
      ..lineTo(0, 1)
      ..lineTo(-.86, .5)
      ..lineTo(-.86, -.5)
      ..close()
      ..moveTo(-.86, -.5)
      ..lineTo(0, 0)
      ..lineTo(.86, -.5)
      ..moveTo(0, 0)
      ..lineTo(0, 1)
      ..moveTo(-.43, -.75)
      ..lineTo(.43, -.25)
      ..lineTo(.43, 0);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(unit);
    for (final center in [
      Offset(size.width / unit - .44, 1.15),
      Offset(size.width / unit - 2.26, .09),
      Offset(.4, size.height / unit - 1.05),
      Offset(2.22, size.height / unit),
    ]) {
      canvas.drawPath(parcel.shift(center), paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ParcelPattern oldDelegate) => oldDelegate.color != color;
}
