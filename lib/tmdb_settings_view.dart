import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'channel_metadata.dart';
import 'external_links.dart';
import 'preference_widgets.dart';

class TmdbSettingsTile extends StatefulWidget {
  const TmdbSettingsTile({super.key, required this.repository});

  final ChannelMetadataRepository repository;

  @override
  State<TmdbSettingsTile> createState() => _TmdbSettingsTileState();
}

class _TmdbSettingsTileState extends State<TmdbSettingsTile> {
  Future<void> _edit() async {
    await showAuralisDialog<void>(
      context: context,
      builder: (_) => _TmdbTokenDialog(widget.repository),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => SettingsActionTile(
    icon: Icons.movie_filter_outlined,
    title: 'TMDB movie and TV metadata',
    subtitle: widget.repository.tmdbConfigured
        ? 'API token saved on this device'
        : 'Add an API Read Access Token',
    onTap: _edit,
  );
}

class _TmdbTokenDialog extends StatefulWidget {
  const _TmdbTokenDialog(this.repository);

  final ChannelMetadataRepository repository;

  @override
  State<_TmdbTokenDialog> createState() => _TmdbTokenDialogState();
}

class _TmdbTokenDialogState extends State<_TmdbTokenDialog> {
  String _value = '';
  String? _error;
  bool _saving = false;

  Future<void> _save(String token) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.repository.saveTmdbToken(token);
      if (mounted) Navigator.pop(context);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save the TMDB token.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AuralisDialog(
    icon: Icons.movie_filter_outlined,
    title: const Text('TMDB movie and TV metadata'),
    description: const Text(
      'Paste the API Read Access Token from your TMDB account.',
    ),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const ValueKey('tmdb-access-token'),
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          enabled: !_saving,
          onChanged: (value) => setState(() {
            _value = value.trim();
            _error = null;
          }),
          decoration: InputDecoration(
            labelText: 'API Read Access Token',
            errorText: _error,
          ),
        ),
        TextButton(
          onPressed: () async {
            try {
              await openExternalLink('https://www.themoviedb.org/settings/api');
            } catch (_) {
              if (context.mounted) {
                showAuralisNotice(context, 'Could not open TMDB.');
              }
            }
          },
          child: const Text('Open TMDB API settings'),
        ),
      ],
    ),
    actions: [
      if (widget.repository.tmdbConfigured)
        TextButton(
          onPressed: _saving ? null : () => _save(''),
          child: const Text('Remove token'),
        ),
      FilledButton(
        onPressed: _saving || _value.isEmpty ? null : () => _save(_value),
        child: Text(_saving ? 'Saving…' : 'Save token'),
      ),
    ],
  );
}

class TmdbAttribution extends StatelessWidget {
  const TmdbAttribution({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    child: Row(
      spacing: 12,
      children: [
        Image.asset(
          'assets/branding/tmdb-blue-short.png',
          width: 68,
          semanticLabel: 'TMDB',
        ),
        const Expanded(
          child: Text(
            'This product uses the TMDB API but is not endorsed or certified by TMDB.',
          ),
        ),
      ],
    ),
  );
}
