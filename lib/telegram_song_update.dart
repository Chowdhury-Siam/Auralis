import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'models.dart';

typedef SongNameEdits = ({String? title, String? artist});

Future<SongNameEdits?> showTelegramSongUpdate(
  BuildContext context,
  Track track, {
  required bool postedAsDocument,
}) {
  final form = GlobalKey<FormState>();
  var title = '', artist = '';

  return showAuralisDialog<SongNameEdits>(
    context: context,
    builder: (dialog) {
      void submit() {
        if (form.currentState?.validate() != true) return;
        FocusScope.of(dialog).unfocus();
        Navigator.pop(dialog, (
          title: title.isEmpty ? null : title,
          artist: artist.isEmpty ? null : artist,
        ));
      }

      Widget field(
        String label,
        String current,
        TextInputAction action,
        ValueChanged<String> onChanged,
      ) => TextFormField(
        contextMenuBuilder: auralisTextContextMenu,
        decoration: InputDecoration(labelText: label, hintText: current),
        textInputAction: action,
        textCapitalization: TextCapitalization.words,
        maxLength: 64,
        onChanged: (value) => onChanged(value.trim()),
        validator: (value) => (value?.trim().runes.length ?? 0) > 64
            ? 'Use 64 characters or fewer.'
            : null,
        onFieldSubmitted: action == TextInputAction.done
            ? (_) => submit()
            : null,
      );

      return AuralisDialog(
        icon: Icons.edit_note_rounded,
        title: const Text('Update Telegram song?'),
        description: Text(
          'Replace the audio in “${track.source}” with a copy containing these lyrics. '
          'Leave either field blank to keep its current value.',
        ),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field('Song title', track.title, TextInputAction.next, (value) {
                title = value;
              }),
              const SizedBox(height: 6),
              field('Artist', track.artist, TextInputAction.done, (value) {
                artist = value;
              }),
              if (postedAsDocument)
                const Text(
                  'For Telegram documents, the title updates the filename and the artist is saved inside the audio file.',
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            autofocus: true,
            onPressed: submit,
            child: const Text('Update song'),
          ),
        ],
      );
    },
  );
}
