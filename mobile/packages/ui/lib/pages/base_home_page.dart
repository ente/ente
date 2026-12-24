import 'package:material_ui/material_ui.dart';

abstract class BaseHomePage extends StatefulWidget {
  const BaseHomePage({super.key});
}

abstract class BaseHomePageState<T extends BaseHomePage> extends State<T> {}
