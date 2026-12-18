import 'dart:async';

import 'package:flutter/material.dart';

import '../app_popups.dart';
import '../preference_widgets.dart';
import '../telegram/telegram_service.dart';
import 'room_bot.dart';
import 'room_telegram.dart';

class ListenTogetherSettingsPanel extends StatefulWidget {
  const ListenTogetherSettingsPanel({
    super.key,
    required this.settings,
    required this.telegram,
  });
  final RoomBotSettings settings;
  final TelegramService telegram;

  @override
  State<ListenTogetherSettingsPanel> createState() =>
      _ListenTogetherSettingsPanelState();
}

class _ListenTogetherSettingsPanelState
    extends State<ListenTogetherSettingsPanel> {
  RoomBotSettings get settings => widget.settings;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !settings.verified) unawaited(settings.verify());
    });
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
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          PreferenceCard(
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
                  title: Text(
                    bot == null ? 'Telegram bot' : '@${bot.username}',
                  ),
                  subtitle: Text(
                    settings.verified
                        ? 'Connected'
                        : settings.configured
                        ? 'Verification needed'
                        : 'No bot configured',
                  ),
                ),
                const Text(
                  'Add a dedicated BotFather bot to host rooms. Auralis starts a private chat with it to deliver songs that Telegram allows you to forward.',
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
          ),
          const PreferenceSection(
            title: 'Music delivery',
            description: 'Both permissions are required to join or host. Turning either off leaves your current room.',
          ),
          PreferenceSwitch(
            title: const Text('Join music channels temporarily'),
            subtitle: const Text(
              'Auralis leaves channels it joins for a room.',
            ),
            value: settings.consent.channels,
            onChanged: settings.busy
                ? null
                : (value) => unawaited(settings.setConsent(channels: value)),
          ),
          PreferenceSwitch(
            title: const Text('Allow delivery through Telegram bots'),
            subtitle: const Text(
              'Auralis can start a private chat with a room bot to receive songs.',
            ),
            value: settings.consent.bot,
            onChanged: settings.busy
                ? null
                : (value) => unawaited(settings.setConsent(bot: value)),
          ),
        ],
      );
    },
  );
}
