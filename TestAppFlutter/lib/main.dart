// Minimal Flutter app for testing Simulacro: memory done wrong on purpose next to some done right, freezes, requests and
// typing. Each button is also a shortcut that needs nobody at the screen: echo timer > /tmp/testapp-flutter-open
// (all: every one of them, one after another).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

/// What outlives every screen, and so keeps what is hung from it.
final prices = StreamController<int>.broadcast();
final session = ValueNotifier<int>(0);

final navigator = GlobalKey<NavigatorState>();

/// Screens that something still holds once closed: each must be in the Memory tab, with the holder named here.
final leaks = <String, Widget Function()>{
  'timer': TimerScreen.new, // _Timer
  'stream': StreamScreen.new, // prices
  'notifier': NotifierScreen.new, // session
  'observer': ObserverScreen.new, // WidgetsFlutterBinding._observers
  'animation': AnimationScreen.new, // WidgetsFlutterBinding._transientCallbacks
  'provided': ProvidedScreen.new, // ShopState.cart
};

/// What piles up without any screen being to blame: more of each every time, among what grows, with who has it.
final piles = <String, void Function()>{
  'pile': () => history.addAll(List.generate(100, (_) => Entry())), // history
  'closure': () { // closure, callbacks
    final basket = Basket();
    callbacks.add(() => basket.items++);
  },
  'strong': () { // Customer.all
    final customer = Customer();
    customer.basket.owner = customer; // alone, Dart frees two that hold each other
    Customer.all['${Customer.all.length}'] = customer;
  },
};
final history = <Entry>[];
final callbacks = <VoidCallback>[];

class Entry {}

class Basket {
  int items = 0;
  Customer? owner;
}

class Customer {
  static final all = <String, Customer>{};
  final basket = Basket();
}

/// Screens that let go of everything: none may be there.
final clean = <String, Widget Function()>{
  'form': FormScreen.new, // Flutter keeps the last text field used, which is not the app's fault
  'tabs': TabsScreen.new,
  'later': LaterScreen.new, // held for three seconds, until its wait ends
};

void main() {
  runApp(MaterialApp(
    navigatorKey: navigator,
    builder: (_, child) => Shop(child: child!),
    home: const HomeScreen(),
  ));
  final inbox = File('/tmp/testapp-flutter-open');
  Timer.periodic(const Duration(milliseconds: 250), (_) {
    if (!inbox.existsSync()) return;
    final name = inbox.readAsStringSync().trim();
    inbox.deleteSync();
    run(name);
  });
}

Future<void> run(String name) async {
  if (name == 'all') {
    for (final each in [...leaks.keys, ...clean.keys, ...piles.keys, 'stack']) {
      await run(each);
    }
  } else if (piles[name] case final add?) {
    add();
  } else if (name == 'stack') {
    // Pushed one over another and left there. Back closes them one by one.
    for (var i = 0; i < 8; i++) {
      navigator.currentState!.push(MaterialPageRoute(builder: (_) => StackedScreen(number: i)));
    }
  } else if (name == 'freeze') {
    blockTheApp();
  } else if (name == 'get') {
    await get();
  } else if (leaks[name] ?? clean[name] case final make?) {
    // Opens the screen and closes it, with whatever it opened, a second later.
    navigator.currentState!.push(MaterialPageRoute(builder: (_) => make()));
    await Future.delayed(const Duration(seconds: 1));
    navigator.currentState!.popUntil((route) => route.isFirst);
    await Future.delayed(const Duration(milliseconds: 500));
  }
}

void blockTheApp() => sleep(const Duration(milliseconds: 1500));

Future<void> get() async {
  final client = HttpClient();
  try {
    final response = await (await client.getUrl(Uri.parse('https://httpbin.org/get'))).close();
    await response.drain<void>();
  } on IOException catch (error) {
    debugPrint('$error');
  } finally {
    client.close();
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('TestApp Flutter')),
        body: ListView(children: [
          for (final name in leaks.keys) button('Leak: $name', name),
          for (final name in clean.keys) button('Clean: $name', name),
          for (final name in piles.keys) button('Grows: $name', name),
          button('Grows: screens that pile up', 'stack'),
          button('Freeze for a second and a half', 'freeze'),
          button('GET', 'get'),
        ]),
      );

  Widget button(String title, String name) => ListTile(title: Text(title), onTap: () => run(name));
}

class StackedScreen extends StatelessWidget {
  const StackedScreen({super.key, required this.number});
  final int number;

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: Text('Stacked $number')));
}

/// Above every screen, as a provider is.
class Shop extends StatefulWidget {
  const Shop({super.key, required this.child});
  final Widget child;

  @override
  State<Shop> createState() => ShopState();
}

class ShopState extends State<Shop> {
  final cart = ValueNotifier<int>(0);

  @override
  Widget build(BuildContext context) => widget.child;
}

// Leaks. What is missing in each is its dispose().

class TimerScreen extends StatefulWidget {
  const TimerScreen({super.key});

  @override
  State<TimerScreen> createState() => _TimerScreenState();
}

class _TimerScreenState extends State<TimerScreen> {
  int ticks = 0;

  @override
  void initState() {
    super.initState();
    Timer.periodic(const Duration(seconds: 1), (_) => ticks++);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Timer')));
}

class StreamScreen extends StatefulWidget {
  const StreamScreen({super.key});

  @override
  State<StreamScreen> createState() => _StreamScreenState();
}

class _StreamScreenState extends State<StreamScreen> {
  int price = 0;

  @override
  void initState() {
    super.initState();
    prices.stream.listen((value) => price = value);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Stream')));
}

class NotifierScreen extends StatefulWidget {
  const NotifierScreen({super.key});

  @override
  State<NotifierScreen> createState() => _NotifierScreenState();
}

class _NotifierScreenState extends State<NotifierScreen> {
  void changed() {}

  @override
  void initState() {
    super.initState();
    session.addListener(changed);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Notifier')));
}

class ObserverScreen extends StatefulWidget {
  const ObserverScreen({super.key});

  @override
  State<ObserverScreen> createState() => _ObserverScreenState();
}

class _ObserverScreenState extends State<ObserverScreen> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Observer')));
}

class AnimationScreen extends StatefulWidget {
  const AnimationScreen({super.key});

  @override
  State<AnimationScreen> createState() => _AnimationScreenState();
}

class _AnimationScreenState extends State<AnimationScreen> {
  void frame(Duration _) => WidgetsBinding.instance.scheduleFrameCallback(frame);

  @override
  void initState() {
    super.initState();
    frame(Duration.zero);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Animation')));
}

class ProvidedScreen extends StatefulWidget {
  const ProvidedScreen({super.key});

  @override
  State<ProvidedScreen> createState() => _ProvidedScreenState();
}

class _ProvidedScreenState extends State<ProvidedScreen> {
  void changed() {}

  @override
  void initState() {
    super.initState();
    context.findAncestorStateOfType<ShopState>()!.cart.addListener(changed);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Provided')));
}

// Clean.

class FormScreen extends StatefulWidget {
  const FormScreen({super.key});

  @override
  State<FormScreen> createState() => _FormScreenState();
}

class _FormScreenState extends State<FormScreen> with SingleTickerProviderStateMixin {
  final text = TextEditingController();
  final focus = FocusNode();
  late final animation = AnimationController(vsync: this, duration: const Duration(seconds: 1))..repeat();

  void changed() {}

  @override
  void initState() {
    super.initState();
    session.addListener(changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      focus.requestFocus();
      showDialog<void>(context: context, builder: (_) => const AlertDialog(content: Text('Dialog')));
    });
  }

  @override
  void dispose() {
    session.removeListener(changed);
    text.dispose();
    focus.dispose();
    animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Form')),
        body: ListView(children: [
          TextField(controller: text, focusNode: focus),
          FadeTransition(opacity: animation, child: const Text('Animated')),
          for (var i = 0; i < 40; i++) ListTile(title: Text('Row $i'), onTap: changed),
        ]),
      );
}

class TabsScreen extends StatefulWidget {
  const TabsScreen({super.key});

  @override
  State<TabsScreen> createState() => _TabsScreenState();
}

class _TabsScreenState extends State<TabsScreen> {
  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Tabs'),
            bottom: const TabBar(tabs: [Tab(text: 'One'), Tab(text: 'Two')]),
          ),
          body: TabBarView(children: [
            const Text('One'),
            TextButton(onPressed: () => setState(() {}), child: const Text('Two')),
          ]),
        ),
      );
}

class LaterScreen extends StatefulWidget {
  const LaterScreen({super.key});

  @override
  State<LaterScreen> createState() => _LaterScreenState();
}

class _LaterScreenState extends State<LaterScreen> {
  bool ready = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    await Future.delayed(const Duration(seconds: 3));
    if (mounted) setState(() => ready = true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: Text(ready ? 'Ready' : 'Later')));
}
