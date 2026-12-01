import 'package:flutter/material.dart';
import '../services/app_lock_service.dart';
import '../theme/zb_tokens.dart';
import '../widgets/zb_pin_pad.dart';

const _pinLength = 6;

class SetPinScreen extends StatefulWidget {
  /// Called after the PIN has been successfully saved.
  final VoidCallback? onPinSet;

  const SetPinScreen({super.key, this.onPinSet});

  @override
  State<SetPinScreen> createState() => _SetPinScreenState();
}

class _SetPinScreenState extends State<SetPinScreen> {
  int _step = 0; // 0 = choose, 1 = confirm
  String _firstPin = '';
  String _input = '';
  bool _saving = false;
  String? _error;

  void _onDigit(String d) {
    if (_input.length >= _pinLength || _saving) return;
    setState(() {
      _input += d;
      _error = null;
    });
    if (_input.length == _pinLength) {
      Future.delayed(const Duration(milliseconds: 120), _onComplete);
    }
  }

  void _onBackspace() {
    if (_input.isEmpty || _saving) return;
    setState(() {
      _input = _input.substring(0, _input.length - 1);
      _error = null;
    });
  }

  void _onClear() {
    if (_input.isEmpty || _saving) return;
    setState(() {
      _input = '';
      _error = null;
    });
  }

  Future<void> _onComplete() async {
    if (!mounted || _saving || _input.length != _pinLength) return;

    if (_step == 0) {
      setState(() {
        _firstPin = _input;
        _input = '';
        _step = 1;
      });
      return;
    }

    if (_input == _firstPin) {
      await _savePin(_input);
    } else {
      setState(() {
        _input = '';
        _error = 'Those PINs don’t match. Nothing was saved. '
            'Try again, or go back to choose a new PIN.';
      });
    }
  }

  Future<void> _savePin(String pin) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await AppLockService.instance.setPin(pin);
      if (mounted) widget.onPinSet?.call();
    } catch (e) {
      debugPrint('PIN SAVE ERROR: $e');
      if (!mounted) return;
      setState(() {
        _saving = false;
        _input = '';
        _error = 'We couldn’t save your PIN. Your money isn’t affected. Try again.';
      });
    }
  }

  void _goBack() {
    if (_saving) return;
    if (_step == 1) {
      setState(() {
        _step = 0;
        _firstPin = '';
        _input = '';
        _error = null;
      });
    } else {
      Navigator.maybePop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ZbColors.of(context);
    // Inside the gate there is no route to pop, so step 1 is the only
    // time Back makes sense. Elsewhere it shows if the screen was pushed.
    final showBack = _step == 1 || Navigator.of(context).canPop();

    final title = _step == 0 ? 'Set your PIN' : 'Confirm your PIN';
    final subtitle = _step == 0
        ? 'Choose a 6-digit PIN to unlock ZeroBars.'
        : 'Enter the same PIN again.';

    return Scaffold(
      backgroundColor: c.canvas,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: ZbSpace.gutter),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: ZbSpace.touch + ZbSpace.s8,
                      child: showBack
                          ? Align(
                        alignment: Alignment.bottomLeft,
                        child: Transform.translate(
                          offset: const Offset(-ZbSpace.s12, 0),
                          child: IconButton(
                            tooltip: 'Back',
                            constraints: const BoxConstraints(
                                minWidth: ZbSpace.touch,
                                minHeight: ZbSpace.touch),
                            icon: Icon(Icons.chevron_left_rounded,
                                size: 28,
                                color: _saving ? c.textMuted : c.textPrimary),
                            onPressed: _saving ? null : _goBack,
                          ),
                        ),
                      )
                          : null,
                    ),
                    const SizedBox(height: ZbSpace.s16),
                    Text('STEP ${_step + 1} OF 2',
                        style: ZbType.ledgerHead(c.textMuted)),
                    const SizedBox(height: ZbSpace.s8),
                    Semantics(
                      header: true,
                      liveRegion: true,
                      child: Text(title, style: ZbType.titleL(c.textPrimary)),
                    ),
                    const SizedBox(height: ZbSpace.s12),
                    Text(subtitle, style: ZbType.bodyL(c.textSecondary)),
                    const SizedBox(height: ZbSpace.s32),
                    ZbPinDots(filled: _input.length, length: _pinLength),
                    const SizedBox(height: ZbSpace.s16),
                    ZbPinStatus(
                      error: _error,
                      busyLabel: _saving ? 'Saving…' : null,
                    ),
                    const Spacer(),
                    ZbPinKeypad(
                      onDigit: _onDigit,
                      onBackspace: _onBackspace,
                      onClear: _onClear,
                    ),
                    const SizedBox(height: ZbSpace.s24),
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