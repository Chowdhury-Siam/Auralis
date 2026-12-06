import 'dart:async';

import 'package:flutter/material.dart';

import '../app_popups.dart';
import '../preference_widgets.dart';
import '../telegram/telegram_service.dart';
import 'room_bot.dart';
import 'room_telegram.dart';

class RoomBotSettingsPanel extends StatefulWidget {
  const RoomBotSettingsPanel({
    super.key,
    required this.settings,
    required this.telegram,
  });
  final RoomBotSettings settings;
  final TelegramService telegram;

  @override
  State<RoomBotSettingsPanel> createState() => _RoomBotSettingsPanelState();
}

class _RoomBotSettingsPanelState extends State<RoomBotSettingsPanel> {
  RoomBotSettings get settings => widget.settings;

  @override
  void initState() {
    super.initState();
    unawaited(settings.verify());
  }

  Future<void> _edit() async {
    var input = '';
    final token = await showAuralisDialog<String>(
      context: context,
      builder: (context) => AuralisDialog(
        icon: Icons.smart_toy_outlined,
        title: Text(
          settings.configured ? 'Replace bot token' : 'Add Telegram bot',
        ),
        content: TextField(
          contextMenuBuilder: auralisTextContextMenu,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'BotFather token'),
          onChanged: (value) => input = value,
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(input),
            child: const Text('Verify and save'),
          ),
        ],
      ),
    );
    if (token != null && mounted) await settings.configure(token);
  }

  Future<void> _remove() async {
    final approved = await confirmAuralisAction(
      context,
      title: 'Remove Telegram bot?',
      message: 'Rooms you share music in will lose delivery through this bot.',
      confirmLabel: 'Remove bot',
      destructive: true,
    );
    if (approved == true && mounted) await settings.remove();
  }

  Future<void> _test() async {
    final approved = await confirmAuralisAction(
      context,
      title: 'Send test audio?',
      message: 'Auralis will start this bot with your Telegram account and send a short test tone to that chat.',
      confirmLabel: 'Send test audio',
    );
    if (approved == true && mounted) {
      await settings.testDelivery(
        () => RoomTelegramAccount.current(widget.telegram),
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([settings, widget.telegram]),
    builder: (context, _) {
      final bot = settings.identity;
      final image = settings.photo;
      return PreferenceCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                backgroundImage: image == null ? null : MemoryImage(image),
                child: image == null
                    ? const Icon(Icons.smart_toy_outlined)
                    : null,
              ),
              title: Text(bot == null ? 'Telegram bot' : '@${bot.username}'),
              subtitle: Text(
                settings.verified
                    ? 'Connected'
                    : settings.configured
                    ? 'Verification needed'
                    : 'No bot configured',
              ),
            ),
            const Text(
              'Use a dedicated BotFather bot to deliver songs that Telegram allows you to forward. Listeners authorize the bot inside the room.',
            ),
            if (settings.busy) const LinearProgressIndicator(),
            if (settings.status case final status?)
              Semantics(liveRegion: true, child: Text(status)),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed: settings.busy ? null : _edit,
                  child: Text(
                    settings.configured ? 'Replace token' : 'Add bot token',
                  ),
                ),
                if (settings.configured) ...[
                  OutlinedButton(
                    onPressed: settings.busy ? null : settings.verify,
                    child: const Text('Test connection'),
                  ),
                  OutlinedButton(
                    onPressed: settings.busy || !widget.telegram.ready
                        ? null
                        : _test,
                    child: const Text('Test music delivery'),
                  ),
                  TextButton(
                    onPressed: settings.busy ? null : _remove,
                    child: const Text('Remove bot'),
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    },
  );
}
