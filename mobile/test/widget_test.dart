import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:queens_game/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('QueensApp smoke test: board page renders', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const QueensApp());
    await tester.pump();

    expect(find.text('Queens ♛'), findsOneWidget);
    expect(find.text('Daily'), findsOneWidget);
    expect(find.text('New game'), findsOneWidget);
    expect(find.byType(GridView), findsOneWidget);

    // Dispose the page so its periodic timer is cancelled.
    await tester.pumpWidget(const SizedBox());
  });
}
