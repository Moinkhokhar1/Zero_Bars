import 'package:flutter/material.dart';
import '../theme/zb_tokens.dart';

// ── PIN dots ─────────────────────────────────────────────────────────────────
// Flat fill when entered, 1.5 outline when empty. 120ms, no shake.

class ZbPinDots extends StatelessWidget {
  const ZbPinDots({super.key, required this.filled, this.length = 6});
  final int filled;
  final int length;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final dur = MediaQuery.of(context).disableAnimations
        ? Duration.zero
        : const Duration(milliseconds: 120);

    return Semantics(
      liveRegion: true,
      label: '$filled of $length digits entered',
      excludeSemantics: true,
      child: Row(
        children: List.generate(length, (i) {
          final on = i < filled;
          return Padding(
            padding: EdgeInsets.only(right: i == length - 1 ? 0 : ZbSpace.s16),
            child: AnimatedContainer(
              duration: dur,
              curve: const Cubic(.4, 0, 1, 1),
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? c.textPrimary : Colors.transparent,
                border: Border.all(color: on ? c.textPrimary : c.strong, width: 1.5),
              ),
            ),
          );
        }),
      ),
    );
  }
}

// ── Status line: busy label or inline error. Reserves two lines. ────────────

class ZbPinStatus extends StatelessWidget {
  const ZbPinStatus({super.key, this.error, this.busyLabel});
  final String? error;
  final String? busyLabel;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final Widget child;
    if (busyLabel != null) {
      child = Row(
        key: const ValueKey('busy'),
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: c.textMuted),
          ),
          const SizedBox(width: ZbSpace.s8),
          Text(busyLabel!, style: ZbType.bodyM(c.textMuted)),
        ],
      );
    } else if (error != null) {
      child = Row(
        key: const ValueKey('error'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Icon(Icons.close_rounded, size: 16, color: c.failed),
          ),
          const SizedBox(width: ZbSpace.s8),
          Expanded(child: Text(error!, style: ZbType.bodyM(c.failed))),
        ],
      );
    } else {
      child = const SizedBox.shrink(key: ValueKey('none'));
    }

    return Semantics(
      liveRegion: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Align(
          alignment: Alignment.topLeft,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 120),
            child: child,
          ),
        ),
      ),
    );
  }
}

// ── Keypad: no borders, radius sm, pressed = bg.sunken ──────────────────────
// Long-press on delete clears. Pass [onBio] to show a biometric key.

class ZbPinKeypad extends StatelessWidget {
  const ZbPinKeypad({
    super.key,
    required this.onDigit,
    required this.onBackspace,
    required this.onClear,
    this.onBio,
  });
  final void Function(String) onDigit;
  final VoidCallback onBackspace;
  final VoidCallback onClear;
  final VoidCallback? onBio;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    Widget row(List<Widget> keys) => Padding(
      padding: const EdgeInsets.only(bottom: ZbSpace.s8),
      child: Row(children: keys.map((k) => Expanded(child: k)).toList()),
    );
    Widget digit(String d) => _Key(
      semanticLabel: d,
      onTap: () => onDigit(d),
      child: Text(d, style: _digitStyle(c)),
    );

    return Column(
      children: [
        row([digit('1'), digit('2'), digit('3')]),
        row([digit('4'), digit('5'), digit('6')]),
        row([digit('7'), digit('8'), digit('9')]),
        row([
          onBio != null
              ? _Key(
            semanticLabel: 'Unlock with biometrics',
            onTap: onBio!,
            child: Icon(Icons.fingerprint, size: 28, color: c.textPrimary),
          )
              : const SizedBox(height: 64),
          digit('0'),
          _Key(
            semanticLabel: 'Delete',
            onTap: onBackspace,
            onLongPress: onClear,
            child: Icon(Icons.backspace_outlined, size: 24, color: c.textPrimary),
          ),
        ]),
      ],
    );
  }

  TextStyle _digitStyle(ZbColors c) => ZbType.titleL(c.textPrimary).copyWith(
    fontSize: 28,
    height: 1,
    fontWeight: FontWeight.w500,
    letterSpacing: 0,
  );
}

class _Key extends StatefulWidget {
  const _Key({
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    this.onLongPress,
  });
  final String semanticLabel;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    final reduce = MediaQuery.of(context).disableAnimations;

    return Semantics(
      button: true,
      label: widget.semanticLabel,
      excludeSemantics: true,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _pressed && !reduce ? 0.98 : 1, // press: .98, 120ms
        duration: const Duration(milliseconds: 120),
        curve: const Cubic(.4, 0, 1, 1),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            onHighlightChanged: (v) => setState(() => _pressed = v),
            borderRadius: BorderRadius.circular(ZbRadius.sm),
            splashFactory: NoSplash.splashFactory,
            highlightColor: c.sunken,
            child: SizedBox(height: 64, child: Center(child: widget.child)),
          ),
        ),
      ),
    );
  }
}