import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'telegram/mtproto_proxy.dart';
import 'telegram/telegram_service.dart';

Future<void> showTelegramProxySettings(
  BuildContext context,
  TelegramService telegram,
) => showAuralisDialog<void>(
  context: context,
  builder: (_) => _TelegramProxyDialog(telegram),
);

class _TelegramProxyDialog extends StatefulWidget {
  const _TelegramProxyDialog(this.telegram);

  final TelegramService telegram;

  @override
  State<_TelegramProxyDialog> createState() => _TelegramProxyDialogState();
}

class _TelegramProxyDialogState extends State<_TelegramProxyDialog> {
  final _server = TextEditingController();
  final _port = TextEditingController();
  final _secret = TextEditingController();
  final _link = TextEditingController();
  MtprotoProxy? _selected;
  List<MtprotoProxy>? _directory;
  String? _message;
  bool _choiceKnown = false;
  bool _busy = false;
  bool _error = false;
  bool _manual = true;

  @override
  void initState() {
    super.initState();
    _run(() async {
      final saved = await widget.telegram.readMtprotoProxy();
      if (mounted) {
        _selected = saved;
        _choiceKnown = true;
      }
    });
  }

  @override
  void dispose() {
    _server.dispose();
    _port.dispose();
    _secret.dispose();
    _link.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _error = false;
      _message = null;
    });
    try {
      await work();
    } on FormatException catch (e) {
      if (mounted) {
        _message = e.message;
        _error = true;
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _select(MtprotoProxy? proxy) => _run(() async {
    await widget.telegram.setMtprotoProxy(proxy);
    if (!mounted) return;
    _selected = proxy;
    _choiceKnown = true;
    _server.clear();
    _port.clear();
    _secret.clear();
    _link.clear();
    _message = proxy == null
        ? 'Direct connection selected.'
        : widget.telegram.canCheckMtprotoProxy
        ? 'Proxy applied. Check it to verify access from this network.'
        : 'Proxy saved for the next Telegram connection.';
  });

  void _changeEntryMode(bool manual) {
    FocusScope.of(context).unfocus();
    setState(() {
      _manual = manual;
      _message = null;
      _error = false;
    });
  }

  void _useEnteredProxy() {
    if (_busy || widget.telegram.busy) return;
    final proxy = _manual
        ? MtprotoProxy.fromFields(
            server: _server.text,
            port: _port.text,
            secret: _secret.text,
          )
        : MtprotoProxy.fromLink(_link.text);
    if (proxy == null) {
      setState(() {
        _message = _manual
            ? 'Enter a server name or IP address, a port from 1 to 65535, and a valid MTProto secret.'
            : 'Paste a valid tg://proxy or https://t.me/proxy link.';
        _error = true;
      });
      return;
    }
    FocusScope.of(context).unfocus();
    _select(proxy);
  }

  Widget _manualFields(bool enabled) => Column(
    spacing: 12,
    children: [
      TextField(
        controller: _server,
        enabled: enabled,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(labelText: 'Server'),
      ),
      TextField(
        controller: _port,
        enabled: enabled,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.next,
        decoration: const InputDecoration(labelText: 'Port'),
      ),
      TextField(
        controller: _secret,
        enabled: enabled,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(labelText: 'Secret'),
        onSubmitted: (_) => _useEnteredProxy(),
      ),
    ],
  );

  Future<void> _refresh() => _run(() async {
    final List<MtprotoProxy> entries;
    try {
      entries = await MtprotoProxyDirectory.fetch();
    } catch (_) {
      throw const FormatException(
        'The SoliSpirit proxy list could not be loaded. Try again or paste a proxy link.',
      );
    }
    if (!mounted) return;
    _directory = entries;
    if (entries.isEmpty) {
      _message = 'SoliSpirit currently lists no verified proxies.';
    }
  });

  Future<void> _check(MtprotoProxy proxy) => _run(() async {
    final latency = await widget.telegram.checkMtprotoProxy(proxy);
    if (mounted) _message = 'Telegram reached in ${latency.inMilliseconds} ms.';
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.telegram,
    builder: (context, _) {
      final enabled = !_busy && !widget.telegram.busy;
      final selected = _selected;
      final startupError = widget.telegram.proxyStartupError;
      return AuralisDialog(
        title: const Text('Telegram proxy'),
        icon: Icons.alt_route_rounded,
        width: 520,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Text(switch (selected) {
              final proxy? => 'Selected proxy · ${proxy.endpoint}',
              null when _choiceKnown => 'Direct connection',
              null when _busy => 'Loading proxy settings…',
              null => 'Proxy setting unavailable',
            }),
            if (startupError != null)
              Text(
                startupError,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: enabled ? () => _select(null) : null,
                  child: const Text('Use direct connection'),
                ),
                if (selected != null && widget.telegram.canCheckMtprotoProxy)
                  OutlinedButton(
                    onPressed: enabled ? () => _check(selected) : null,
                    child: const Text('Check proxy'),
                  ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ChoiceChip(
                  label: const Text('Manual entry'),
                  selected: _manual,
                  onSelected: enabled ? (_) => _changeEntryMode(true) : null,
                ),
                ChoiceChip(
                  label: const Text('Paste link'),
                  selected: !_manual,
                  onSelected: enabled ? (_) => _changeEntryMode(false) : null,
                ),
              ],
            ),
            if (_manual)
              _manualFields(enabled)
            else
              TextField(
                controller: _link,
                enabled: enabled,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  labelText: 'MTProto proxy link',
                ),
                onSubmitted: (_) => _useEnteredProxy(),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                onPressed: enabled ? _useEnteredProxy : null,
                child: Text(_manual ? 'Use proxy' : 'Use proxy link'),
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_message case final message?)
              Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  style: _error
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
              ),
            const Divider(),
            const Text('SoliSpirit public proxies'),
            const Text(
              'These servers are operated by third parties. Choose one to use it.',
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: enabled ? _refresh : null,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(
                  _directory == null
                      ? 'Fetch public proxies'
                      : 'Refresh public proxies',
                ),
              ),
            ),
            if (_directory case final entries? when entries.isNotEmpty)
              Column(
                children: [
                  for (final proxy in entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        proxy.endpoint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      selected: proxy == selected,
                      trailing: Icon(
                        proxy == selected
                            ? Icons.check_rounded
                            : Icons.chevron_right_rounded,
                      ),
                      enabled: enabled,
                      onTap: proxy == selected ? null : () => _select(proxy),
                    ),
                ],
              ),
          ],
        ),
      );
    },
  );
}
