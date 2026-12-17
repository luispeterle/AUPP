import 'package:aupp/components/ocupado.dart';
import 'package:aupp/api/portable-prefs.dart';
import 'package:flutter/material.dart';
import 'package:aupp/disguise/calculator-gate.dart';
import 'package:aupp/settings/constants/preferences-keys.dart';

/// Configurações → "Disfarce e demonstração". The calculator disguise
/// is optional (off on a fresh install); the demo can be opened from here
/// too, so it doesn't depend on the calculator.
class DisguiseSettingsPage extends StatefulWidget {
  const DisguiseSettingsPage({Key? key}) : super(key: key);

  @override
  State<DisguiseSettingsPage> createState() => _DisguiseSettingsPageState();
}

class _DisguiseSettingsPageState extends State<DisguiseSettingsPage> {
  bool _enabled = CalculatorGate.enabled;

  Future<void> _setEnabled(bool on) async {
    final feito = await Ocupado.rodar(context, () async {
      await PortablePrefs.setBool(PreferencesKeys.disguiseEnabled, on);
      return true;
    });
    if (feito != true || !mounted) return;
    CalculatorGate.settingChanged();
    setState(() => _enabled = on);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Disfarce')),
      body: ListView(
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.calculate),
            title: const Text('Disfarce de calculadora'),
            subtitle: Text(
              'O app abre como uma calculadora. Digite ${CalculatorGate.code} '
              'e C para entrar. '
              'Vale a partir da próxima abertura.',
            ),
            value: _enabled,
            onChanged: _setEnabled,
          ),
        ],
      ),
    );
  }
}
