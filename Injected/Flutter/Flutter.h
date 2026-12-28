// What an app made with Flutter needs of its own. Flutter draws its screens itself and Dart opens its own connections,
// so UIKit and URLSession, where the rest of the library looks, see one view and no requests. One file per matter:
//
// - Flutter.m: whether the app is one, its engine, and the names of what is on screen (the semantics tree);
// - Dart.m: the Dart VM service, the debugging connection every debug build already opens on this Mac's loopback. The
//   library only asks it questions, it opens nothing. The requests of Dart's HttpClient (http, dio…) and slow animations;
// - Widgets.m: the file and line of what is on screen;
// - Alive.m: the objects of Dart, and the widgets that are gone and something still holds;
// - Typing.m: what is typed, which goes through a hidden view of Flutter's and not a UITextField;
// - Sockets.m: the simulated network, on the connections Dart starts.
//
// In an app without Flutter nothing here does anything. A release build has no VM service (the simulator only runs
// debug ones).
#import <UIKit/UIKit.h>

// For the rest of the library.
BOOL SMCIsFlutter(void);
void SMCFlutterInstall(void);
/// The value of an element as it can be told: of a field that hides or hid its text, only that it has some.
NSString *SMCFlutterValue(id object, NSString *value);
/// `type`, for the view that takes the keys in Flutter. NO if that is not what `input` is.
BOOL SMCFlutterInsert(id input, NSString *text);
BOOL SMCFlutterScroll(id element, UIAccessibilityScrollDirection direction);
/// Where in the app's Dart code is the screen with that title, and what says `label` on it (it first, then what holds
/// it). `done` runs on the main thread, with nil where the app was not built to say it (`flutter run` and Xcode do).
void SMCFlutterCode(NSString *title, NSString *label, void (^done)(NSDictionary *screen, NSArray *widgets));
/// How many objects of the app's Dart classes there are, and the states that were disposed of and are still held, with
/// what holds each. `done` runs on the main thread, with nil if Dart does not answer. NO in an app without it.
/// With `why`, names of classes: instead, what holds the last object of each.
BOOL SMCFlutterMemory(NSArray *why, void (^done)(NSDictionary *found));

// Between these files.
void SMCPauseAtStart(void);
void SMCFollowDart(NSURL *service);
void SMCTypingInstall(void);
/// Every question goes through this queue, never the main thread: Dart answers from there.
extern dispatch_queue_t gDart;
NSDictionary *SMCAsk(NSString *method, NSDictionary<NSString *, NSString *> *arguments);

// What comes from Dart is only used after looking at what it is.
static inline NSDictionary *SMCDictionary(id value) { return [value isKindOfClass:NSDictionary.class] ? value : nil; }
static inline NSArray *SMCArray(id value) { return [value isKindOfClass:NSArray.class] ? value : nil; }
static inline NSString *SMCString(id value) { return [value isKindOfClass:NSString.class] ? value : nil; }
static inline NSNumber *SMCNumberOrNil(id value) { return [value isKindOfClass:NSNumber.class] ? value : nil; }
static inline double SMCNumber(id value) { return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : 0; }
