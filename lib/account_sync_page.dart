import 'package:flutter/material.dart';

import 'preference_widgets.dart';
import 'settings_view.dart';

class AccountSyncPage extends StatelessWidget {
  const AccountSyncPage({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScaffold(
    title: 'Account & sync',
    parent: 'Data & sync',
    body: Align(
      alignment: Alignment.topCenter,
      child: PreferenceCard(
        child: ListTile(
          leading: PreferenceIcon(Icons.construction_rounded),
          title: Text('Under construction'),
          subtitle: Text('Online sync is upcoming.'),
        ),
      ),
    ),
  );
}
