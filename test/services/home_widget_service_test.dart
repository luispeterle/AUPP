// What the calendar widget receives for the reminders' blue dots.
import 'package:aupp/services/home-widget-service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('dias de lembrete sem repetir, em ordem', () {
    expect(
      HomeWidgetService.reminderDaysValue([
        DateTime(2027, 3, 12),
        DateTime(2027, 3, 10),
        DateTime(2027, 3, 10),
      ]),
      '2027-03-10,2027-03-12',
    );
  });
}
