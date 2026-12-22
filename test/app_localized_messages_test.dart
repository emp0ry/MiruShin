import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/app/localization/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('names made by the app are translated, real titles are kept', () async {
    final l10n = await AppLocalizations.load(const Locale('ru'));
    expect(l10n.numbered('Episode 4'), 'Эпизод 4');
    expect(l10n.numbered('Season 2'), 'Сезон 2');
    expect(l10n.numbered('Server 1'), 'Сервер 1');
    expect(l10n.numbered('Episode 4: Drama'), 'Episode 4: Drama');
    expect(l10n.numbered('Drama'), 'Drama');
  });

  test('messages with a variable part are translated', () async {
    final l10n = await AppLocalizations.load(const Locale('ru'));
    expect(
      l10n.message('Request failed with HTTP 404.'),
      'Запрос завершился ошибкой HTTP 404.',
    );
    expect(
      l10n.message('Next episode failed: Addon is no longer installed.'),
      'Не удалось включить следующий эпизод: Аддон больше не установлен.',
    );
    expect(l10n.message('Unknown: text'), 'Unknown: text');
  });
}
