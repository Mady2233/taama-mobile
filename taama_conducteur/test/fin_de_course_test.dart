import 'package:flutter_test/flutter_test.dart';
import 'package:taama_conducteur/services/fin_de_course.dart';

void main() {
  test('signaler prévient chaque écoute, une fois par course terminée', () {
    var appels = 0;
    void ecoute() => appels++;
    FinDeCourse.version.addListener(ecoute);
    addTearDown(() => FinDeCourse.version.removeListener(ecoute));

    FinDeCourse.signaler();
    FinDeCourse.signaler();

    expect(appels, 2);
  });
}
