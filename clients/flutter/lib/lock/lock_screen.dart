import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'app_lock.dart';

/// Hides [child] while the lock is closed. It stays alive: messages arrive and
/// the screen is where it was.
class LockGate extends StatelessWidget {
  const LockGate({super.key, required this.lock, required this.child});

  final AppLock lock;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lock,
    builder: (context, _) => Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => lock.touch(),
      onPointerSignal: (_) => lock.touch(),
      onPointerHover: (_) => lock.touch(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: lock.closed,
            child: ExcludeFocus(
              excluding: lock.closed,
              child: TickerMode(enabled: !lock.closed, child: child),
            ),
          ),
          if (lock.closed)
            lock.loaded
                // Outside the navigator, so text fields need an overlay.
                ? Overlay.wrap(child: LockScreen(lock: lock))
                : const Material(),
        ],
      ),
    ),
  );
}

class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.lock});

  final AppLock lock;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final _code = TextEditingController();
  final _focus = FocusNode();
  Timer? _tick;
  bool _busy = false;
  bool _wrong = false;
  bool _obscureCode = true;
  bool _useTextCode = false;

  bool get _pinMode => widget.lock.usesNumericPad && !_useTextCode;

  bool get _hasTextCodeFallback =>
      widget.lock.numericCode == true &&
      widget.lock.hasEraseCode &&
      widget.lock.eraseNumericCode != true;

  bool get _canSubmitPin {
    final length = _code.text.length;
    if (length < AppLock.minCode || _busy || widget.lock.wait > Duration.zero) {
      return false;
    }
    final regularLength = widget.lock.codeLength;
    final eraseLength = widget.lock.eraseCodeLength;
    if (length == regularLength || length == eraseLength) return true;
    return regularLength == null && eraseLength == null;
  }

  int get _maxPinLength {
    final regular = widget.lock.codeLength ?? AppLock.maxCode;
    final erase =
        widget.lock.hasEraseCode && widget.lock.eraseNumericCode == true
        ? widget.lock.eraseCodeLength ?? AppLock.maxCode
        : regular;
    return regular > erase ? regular : erase;
  }

  @override
  void initState() {
    super.initState();
    // Shows how long to wait.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_pinMode) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _code.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final code = _code.text;
    if (_busy || code.isEmpty || widget.lock.wait > Duration.zero) return;
    setState(() {
      _busy = true;
      _wrong = false;
    });
    UnlockResult? result;
    try {
      result = await widget.lock.unlock(code);
    } catch (_) {
      // Shown as a wrong code: nothing about it is known.
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _wrong = result != UnlockResult.opened;
      _obscureCode = true;
      _code.clear();
    });
    if (!_pinMode) _focus.requestFocus();
  }

  void _digit(String digit) {
    if (_busy ||
        widget.lock.wait > Duration.zero ||
        _code.text.length >= _maxPinLength) {
      return;
    }
    setState(() {
      _wrong = false;
      _code.text += digit;
    });
  }

  void _deleteDigit() {
    if (_busy || widget.lock.wait > Duration.zero || _code.text.isEmpty) return;
    setState(() {
      _wrong = false;
      _code.text = _code.text.substring(0, _code.text.length - 1);
    });
  }

  Widget _pinKey({required String digit, required ThemeData theme}) => SizedBox(
    width: 64,
    height: 64,
    child: FilledButton.tonal(
      key: ValueKey('lock-digit-$digit'),
      onPressed:
          _busy ||
              widget.lock.wait > Duration.zero ||
              _code.text.length >= _maxPinLength
          ? null
          : () => _digit(digit),
      style: FilledButton.styleFrom(
        shape: const CircleBorder(),
        padding: EdgeInsets.zero,
        foregroundColor: theme.colorScheme.onSurface,
      ),
      child: Text(digit, style: theme.textTheme.titleLarge),
    ),
  );

  Widget _pinPad(AppLocalizations strings, ThemeData theme) {
    final waiting = widget.lock.wait > Duration.zero;
    final length = _code.text.length;
    final primaryLength = widget.lock.codeLength ?? 6;
    final eraseLength =
        widget.lock.hasEraseCode && widget.lock.eraseNumericCode != false
        ? widget.lock.eraseCodeLength ?? primaryLength
        : 0;
    final slots = (primaryLength > eraseLength ? primaryLength : eraseLength)
        .clamp(length, AppLock.maxCode);
    final error = waiting
        ? '${strings.lockWait} ${_clock(widget.lock.wait)}'
        : _wrong
        ? strings.lockWrong
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          key: const ValueKey('lock-pin-indicators'),
          label: strings.lockPinProgress(length),
          child: ExcludeSemantics(
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var index = 0; index < slots; index++) ...[
                        if (index > 0) const SizedBox(width: 12),
                        Container(
                          key: ValueKey('lock-pin-dot-$index'),
                          width: 13,
                          height: 13,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: index < length
                                ? theme.colorScheme.primary
                                : Colors.transparent,
                            border: Border.all(
                              color: index < length
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.outline,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ]) ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (final digit in row) _pinKey(digit: digit, theme: theme),
            ],
          ),
          const SizedBox(height: 8),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            SizedBox(
              width: 64,
              height: 64,
              child: IconButton(
                key: const ValueKey('lock-delete-digit'),
                tooltip: strings.lockDeleteDigit,
                onPressed: _busy || waiting ? null : _deleteDigit,
                icon: const Icon(Icons.backspace_outlined),
              ),
            ),
            _pinKey(digit: '0', theme: theme),
            SizedBox(
              width: 64,
              height: 64,
              child: FilledButton(
                key: const ValueKey('lock-open'),
                onPressed: _canSubmitPin ? _submit : null,
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: EdgeInsets.zero,
                ),
                child: _busy
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.lock_open_rounded,
                        semanticLabel: strings.lockOpen,
                      ),
              ),
            ),
          ],
        ),
        if (error != null) ...[
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              key: const ValueKey('lock-error'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ],
        if (_hasTextCodeFallback) ...[
          const SizedBox(height: 8),
          TextButton(
            key: const ValueKey('lock-use-text-code'),
            onPressed: () => setState(() {
              _useTextCode = true;
              _code.clear();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _focus.requestFocus();
              });
            }),
            child: Text(strings.lockUseTextCode),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final wait = widget.lock.wait;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final short = MediaQuery.sizeOf(context).height - keyboard < 400;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: 24,
              vertical: short ? 8 : 24,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Card(
                color: theme.colorScheme.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                  side: BorderSide(color: theme.colorScheme.outline),
                ),
                child: Padding(
                  padding: EdgeInsets.all(short ? 16 : 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!short) ...[
                        Align(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer,
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Icon(
                                Icons.lock_outline_rounded,
                                size: 32,
                                color: theme.colorScheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      Text(
                        strings.lockTitle,
                        textAlign: TextAlign.center,
                        style: short
                            ? theme.textTheme.titleMedium
                            : theme.textTheme.headlineSmall,
                      ),
                      if (!short) ...[
                        const SizedBox(height: 8),
                        Text(
                          strings.lockEntryHint,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      SizedBox(height: short ? 12 : 24),
                      if (_pinMode)
                        _pinPad(strings, theme)
                      else ...[
                        CodeField(
                          key: const ValueKey('lock-code'),
                          controller: _code,
                          focus: _focus,
                          label: strings.lockCode,
                          obscureText: _obscureCode,
                          suffixIcon: IconButton(
                            key: const ValueKey('lock-code-visibility'),
                            tooltip: _obscureCode
                                ? strings.lockRevealCode
                                : strings.lockHideCode,
                            onPressed: () => setState(() {
                              _obscureCode = !_obscureCode;
                            }),
                            icon: Icon(
                              _obscureCode
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                          error: wait > Duration.zero
                              ? '${strings.lockWait} ${_clock(wait)}'
                              : _wrong
                              ? strings.lockWrong
                              : null,
                          onSubmitted: _submit,
                        ),
                        if (_hasTextCodeFallback) ...[
                          const SizedBox(height: 8),
                          TextButton(
                            key: const ValueKey('lock-use-pin-pad'),
                            onPressed: () => setState(() {
                              _useTextCode = false;
                              _code.clear();
                              _focus.unfocus();
                            }),
                            child: Text(strings.lockUsePinPad),
                          ),
                        ],
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          key: const ValueKey('lock-open'),
                          onPressed: _busy || wait > Duration.zero
                              ? null
                              : _submit,
                          icon: _busy
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.lock_open_rounded),
                          label: Text(strings.lockOpen),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(52),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _clock(Duration time) {
    final seconds = time.inSeconds + 1;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}

/// A field for a code. The keyboard must not learn it.
class CodeField extends StatelessWidget {
  const CodeField({
    super.key,
    required this.controller,
    required this.label,
    required this.onSubmitted,
    this.focus,
    this.error,
    this.obscureText = true,
    this.suffixIcon,
  });

  final TextEditingController controller;
  final String label;
  final FocusNode? focus;
  final String? error;
  final bool obscureText;
  final Widget? suffixIcon;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focus,
    keyboardType: TextInputType.visiblePassword,
    obscureText: obscureText,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    maxLength: AppLock.maxCode,
    decoration: InputDecoration(
      labelText: label,
      errorText: error,
      errorMaxLines: 3,
      counterText: '',
      suffixIcon: suffixIcon,
    ),
    onSubmitted: (_) => onSubmitted(),
  );
}

/// Asks for the code, then opens the settings of the lock.
Future<void> openLockSettings(BuildContext context, AppLock lock) async {
  if (lock.enabled && !await _confirm(context, lock)) return;
  if (!context.mounted) return;
  if (!lock.enabled) {
    final code = await _newCode(
      context,
      AppLocalizations.of(context).lockCodeNew,
    );
    if (code == null) return;
    await lock.setCode(code);
    if (!context.mounted) return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => _LockSettings(lock: lock),
  );
}

Future<bool> _confirm(BuildContext context, AppLock lock) async {
  final done = await showDialog<bool>(
    context: context,
    builder: (_) => _CodeDialog(
      title: AppLocalizations.of(context).lockCodeCurrent,
      check: (code) async => await lock.confirm(code)
          ? null
          : context.mounted
          ? AppLocalizations.of(context).lockWrong
          : '',
    ),
  );
  return done ?? false;
}

/// Asks for a new code twice; null if cancelled.
Future<String?> _newCode(BuildContext context, String title) async {
  String? accepted;
  final done = await showDialog<bool>(
    context: context,
    builder: (_) => _CodeDialog(
      title: title,
      twice: true,
      check: (code) async {
        accepted = code;
        return null;
      },
    ),
  );
  return done ?? false ? accepted : null;
}

class _CodeDialog extends StatefulWidget {
  const _CodeDialog({
    required this.title,
    required this.check,
    this.twice = false,
  });

  final String title;
  final bool twice;

  /// Returns what is wrong with the code, or null.
  final Future<String?> Function(String code) check;

  @override
  State<_CodeDialog> createState() => _CodeDialogState();
}

class _CodeDialogState extends State<_CodeDialog> {
  final _code = TextEditingController();
  final _again = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final strings = AppLocalizations.of(context);
    final code = _code.text;
    if (widget.twice) {
      final error = code.length < AppLock.minCode
          ? strings.lockCodeShort
          : code != _again.text
          ? strings.lockCodeDiffers
          : null;
      if (error != null) {
        setState(() => _error = error);
        return;
      }
    }
    setState(() => _busy = true);
    String? error;
    try {
      error = await widget.check(code);
    } catch (_) {
      error = strings.lockWrong;
    }
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, true);
      return;
    }
    _code.clear();
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CodeField(
            key: const ValueKey('code'),
            controller: _code,
            label: strings.lockCode,
            error: _error,
            onSubmitted: widget.twice ? () {} : _submit,
          ),
          if (widget.twice) ...[
            const SizedBox(height: 12),
            CodeField(
              key: const ValueKey('code-again'),
              controller: _again,
              label: strings.lockCodeAgain,
              onSubmitted: _submit,
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('code-ok'),
          onPressed: _busy ? null : _submit,
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  }
}

class _LockSettings extends StatelessWidget {
  const _LockSettings({required this.lock});

  final AppLock lock;

  Future<void> _change(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    final hadErase = lock.hasEraseCode;
    final code = await _newCode(context, strings.lockCodeNew);
    if (code == null) return;
    await lock.setCode(code);
    if (!hadErase || !context.mounted) return;
    // It was bound to the previous code.
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(strings.lockEraseGone)));
  }

  Future<void> _eraseCode(BuildContext context) async {
    final strings = AppLocalizations.of(context);
    if (lock.hasEraseCode) {
      await lock.setEraseCode(null);
      return;
    }
    await showDialog<bool>(
      context: context,
      builder: (_) => _CodeDialog(
        title: strings.lockErase,
        twice: true,
        check: (code) async =>
            await lock.setEraseCode(code) ? null : strings.lockEraseSame,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: lock,
      builder: (context, _) => AlertDialog(
        title: Text(strings.lockSettings),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(strings.lockHint),
            const SizedBox(height: 12),
            DropdownMenu<int>(
              key: const ValueKey('lock-delay'),
              initialSelection: lock.minutes,
              requestFocusOnTap: false,
              expandedInsets: EdgeInsets.zero,
              label: Text(strings.lockDelay),
              dropdownMenuEntries: [
                for (final minutes in AppLock.delays)
                  DropdownMenuEntry(
                    value: minutes,
                    label: minutes == 0
                        ? strings.lockDelayNone
                        : strings.lockDelayMinutes(minutes),
                  ),
              ],
              onSelected: (value) {
                if (value != null) unawaited(lock.setMinutes(value));
              },
            ),
            const SizedBox(height: 8),
            ListTile(
              key: const ValueKey('lock-change'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.lockChange),
              onTap: () => _change(context),
            ),
            SwitchListTile(
              key: const ValueKey('lock-erase'),
              contentPadding: EdgeInsets.zero,
              value: lock.hasEraseCode,
              title: Text(strings.lockErase),
              subtitle: Text(strings.lockEraseHint),
              onChanged: (_) => _eraseCode(context),
            ),
            ListTile(
              key: const ValueKey('lock-now'),
              contentPadding: EdgeInsets.zero,
              title: Text(strings.lockNow),
              onTap: () {
                Navigator.pop(context);
                lock.lock();
              },
            ),
            ListTile(
              key: const ValueKey('lock-off'),
              contentPadding: EdgeInsets.zero,
              textColor: Theme.of(context).colorScheme.error,
              title: Text(strings.lockOff),
              onTap: () {
                Navigator.pop(context);
                unawaited(lock.disable());
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    );
  }
}
