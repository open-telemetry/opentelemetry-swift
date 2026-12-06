# UIKit Screens

Status: experimental. Shared names and processors: [Screen README](../README.md).

The UIKit front end reports the app's own view controllers as screens, named after their classes. It skips navigation, tab, split and page view controllers, including the app's subclasses of them, and reports the screens inside instead. It also skips a child that is part of another screen, and view controllers in a window above `.normal`, such as a toast. A child counts only when a container shows it as one of its screens, such as a navigation controller's `viewControllers`; a pane, or the pages of a page view controller placed directly inside a screen, such as a product screen's carousel, are part of the screen around them. Screens under the app's own root container, or under a SwiftUI root, still count. A tab bar controller lists every child as a tab, so a child added to one with `addChild(_:)` counts. `ScreenTrackingCustomization` opts any of them back in. It swizzles `viewDidAppear(_:)`, `viewDidDisappear(_:)` and `present(_:animated:completion:)` to put each screen on the tracker's stack and take it off, so a dismissed sheet makes the screen beneath it current again. With `recordsNavigation` on, the default, it also swizzles the container calls that navigate, and reports each event's [navigation type](#navigation-types). With `recordsTimeToFirstDraw` on, the default, it swizzles `viewDidLoad` and `viewWillAppear(_:)`, and each instance records one `app.screen.time_to_first_draw` span, from `viewDidLoad` to the first frame displayed after its first `viewWillAppear(_:)`. A view controller loaded before the current screen became current, such as a preloaded tab, starts at `viewWillAppear(_:)` instead.

The span ends at the first frame, before the transition animation finishes.

![The view controller lifecycle. init and loadView fall outside the span. The span runs from viewDidLoad to the first frame across two stretches: the rest of viewDidLoad and the wait to be shown; appearance callbacks, first layout, render and display. The transition animation and viewDidAppear fall after it.](img/uikit-lifecycle.svg)

Register the [processors](../docs/setup.md), then install on the main thread:

```swift
import ScreenInstrumentation

ScreenInstrumentation.install()
```

## Instance properties

### `ScreenInstrumentationConfiguration.UIKitOptions`

Pass it as `uiKit` in the [configuration](../README.md#screeninstrumentationconfiguration). `nil` swizzles nothing.

<dl>
<dt><code>bundle</code></dt>
<dd>The bundle whose classes are tracked. Defaults to <code>.main</code>, which excludes framework view controllers.</dd>
<dt><code>tracksHostingControllers</code></dt>
<dd>Reports <code>UIHostingController</code>s as UIKit screens, whatever bundle their class comes from, so a plain <code>UIHostingController(rootView:)</code> counts too. Defaults to <code>false</code>; <a href="../SwiftUI/README.md"><code>otelScreen</code></a> names them better. With it off, a UIKit container call that leads to a hosting controller, such as <code>setViewControllers(_:animated:)</code>, a new window root, or presenting or dismissing a hosting controller inside another container, has no tracked screen to label: the SwiftUI screen still becomes current, but its <code>app.navigation.type</code> can be missing or wrong.</dd>
</dl>

### `ScreenTrackingCustomization`

Adopt it to rename a view controller or exclude it. It overrides `bundle` and `tracksHostingControllers`.

<dl>
<dt><code>customScreenName</code> <em>Read only</em></dt>
<dd>The name to report, or <code>nil</code> for the class name, without module prefix or generic arguments. Required, with no default, for the same reason as <code>tracksScreen</code>: a subclass's own name must <code>override</code> its parent's to be read.</dd>
<dt><code>tracksScreen</code> <em>Read only</em></dt>
<dd>Whether to report it. Required, with no default, so a subclass that returns <code>false</code> must <code>override</code> its parent's value and the opt-out takes effect. Return <code>false</code> for sensitive or pass-through screens.</dd>
</dl>

```swift
final class LoginViewController: UIViewController, ScreenTrackingCustomization {
  var customScreenName: String? { "Login" }
  var tracksScreen: Bool { true }
}

final class DebugViewController: UIViewController, ScreenTrackingCustomization {
  var customScreenName: String? { nil }
  var tracksScreen: Bool { false }
}
```

### `app.screen.time_to_first_draw`

<dl>
<dt>Scope</dt>
<dd><code>io.opentelemetry.screen.uikit</code></dd>
<dt>Start time</dt>
<dd><code>viewDidLoad</code>, when the subclass calls <code>super</code>. <code>viewWillAppear(_:)</code> for a view controller loaded before the current screen became current.</dd>
<dt>End time</dt>
<dd>The first frame displayed after the first <code>viewWillAppear(_:)</code>, read from the display link.</dd>
<dt>Attributes</dt>
<dd><code>app.screen.name</code>; <code>app.screen.type</code> = <code>uikit</code>.</dd>
</dl>

Apple documents this order in [Displaying and managing views with a view controller][seq]. Each row cites Apple's wording.

| Lifecycle step                                    | In span | Time spent on                               | Source                                                                                         |
| ------------------------------------------------- | :-----: | ------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| `init(nibName:bundle:)`, `init(coder:)`           | —       | Creating the view controller                | [Guide][seq]: "creates that object using its `init(coder:)` method"                            |
| `loadView`                                        | —       | Building or unarchiving the view            | [`loadView()`][loadView]: called "when its view property is requested but is currently nil"    |
| `viewDidLoad`                                     | Start   | Setup after `super`; waiting to be shown    | [`viewDidLoad()`][viewDidLoad]: "after the view controller has loaded its view hierarchy"      |
| `viewWillAppear(_:)`                              | ✓       | Appearance work; the draw read starts       | [`viewWillAppear(_:)`][viewWillAppear]: "before any animations are configured"                 |
| `viewIsAppearing(_:)`                             | ✓       | Updating views with final traits and size   | [`viewIsAppearing(_:)`][viewIsAppearing]: "both callbacks occur within the same CATransaction" |
| `viewWillLayoutSubviews`, `viewDidLayoutSubviews` | ✓       | First layout                                | [Guide][seq]: "Updates the layout of the view hierarchy"                                       |
| First frame                                       | End     | Rendering and displaying the view           | [Guide][seq]: "Displays the views onscreen"                                                    |
| Transition animation                              | —       | Push or presentation animation, if animated | [Guide][seq]: `viewDidAppear(_:)` comes "after any animations complete"                        |
| `viewDidAppear(_:)`                               | —       | Sets the current screen                     | [`viewDidAppear(_:)`][viewDidAppear]: "its view was added to a view hierarchy"                 |

<dl>
<dt>Waiting to be shown</dt>
<dd>A view loads on first access to <a href="https://developer.apple.com/documentation/uikit/uiviewcontroller/view"><code>view</code></a>, not on presentation, so a parent that touches it early starts the span early.</dd>
<dt>First frame</dt>
<dd>Changes made in <code>viewWillAppear(_:)</code> and <code>viewIsAppearing(_:)</code> "become visible to the user at the same time", in one transaction. A <code>CADisplayLink</code> started in <code>viewWillAppear(_:)</code> ignores its first refresh, when that transaction renders, and ends the span at the second, when it is displayed.</dd>
<dt>Background</dt>
<dd>A display link pauses in the background. Entering the background before the first frame cancels the read, and the screen records no span: neither <code>viewWillAppear(_:)</code> nor <code>viewDidAppear(_:)</code> runs on return to the foreground, so a read restarted at the next appearance would count the time in between.</dd>
<dt>Disappearance</dt>
<dd>A screen that disappears before the first frame, such as one pushed and popped without animation, cancels the read and records no span: that frame would not show it.</dd>
<dt>Transition animation (future scope)</dt>
<dd>Not measured. A possible UIKit-only <code>app.screen.transition</code> span would run from <code>viewWillAppear(_:)</code> to <code>viewDidAppear(_:)</code>, for animated, non-interactive transitions only. It cannot be a child of <code>time_to_first_draw</code>, which ends where the transition begins. UIKit fixes most of its length, so dropped frames during it would say more than its duration. SwiftUI has no public transition-end callback to match.</dd>
<dt>Navigation event timing</dt>
<dd><code>app.navigation.complete</code> fires at <code>viewDidAppear(_:)</code>, after the transition, so a cancelled interactive pop never changes the screen. A dismissal fires at the dismissed screen's <code>viewDidDisappear(_:)</code>. SwiftUI fires at <code>onAppear</code>, before the first frame, or at the removed screen's <code>onDisappear</code> for a pop. The spans align; the event timestamps do not.</dd>
</dl>

[seq]: https://developer.apple.com/documentation/uikit/displaying-and-managing-views-with-a-view-controller#Prepare-your-views-to-appear-onscreen
[loadView]: https://developer.apple.com/documentation/uikit/uiviewcontroller/loadview()
[viewDidLoad]: https://developer.apple.com/documentation/uikit/uiviewcontroller/viewdidload()
[viewWillAppear]: https://developer.apple.com/documentation/uikit/uiviewcontroller/viewwillappear(_:)
[viewIsAppearing]: https://developer.apple.com/documentation/uikit/uiviewcontroller/viewisappearing(_:)
[viewDidAppear]: https://developer.apple.com/documentation/uikit/uiviewcontroller/viewdidappear(_:)

The span excludes work that finishes after the first frame, such as a request that fills the screen. A view controller loaded before `install()` reports the screen change but no span.

### Navigation types

The type comes from the container call that caused the navigation, not from the appearance flags. The flags alone read a replace or reset as a push, a pop to root as a pop, and a cancelled edge-swipe as a push. Each call is held until the screen it leads to appears, and dropped if its transition is cancelled: both an edge-swipe pop and a swipe-down call `pop` or `dismiss` as the gesture starts, before the user commits.

| Value     | Detected from                                                                                                                             |
| --------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `initial` | The first screen of the process, labelled by the tracker                                                                                  |
| `push`    | `pushViewController(_:animated:)`; `setViewControllers(_:animated:)` that keeps the stack and adds to it                                  |
| `pop`     | `popViewController(animated:)`; a pop to root or to a view controller one level down; `setViewControllers` that drops the top             |
| `pop_to`  | `popToRootViewController(animated:)` or `popToViewController(_:animated:)` across several levels; `setViewControllers` that drops several |
| `replace` | `setViewControllers` that swaps only the top                                                                                              |
| `reset`   | `setViewControllers` that replaces the whole stack; a new `UIWindow.rootViewController`                                                   |
| `modal`   | `present(_:animated:completion:)`                                                                                                         |
| `dismiss` | A screen's `viewDidDisappear(_:)` while it, or a container holding it, is being dismissed                                                |
| `switch`  | The `selectedIndex` and `selectedViewController` setters of `UITabBarController`; code that sets `selectedIndex` bypasses the other       |

A screen popped or dismissed, or held by a container that is, leaves the stack, and the newest screen still visible beneath it becomes current, whichever front end reported it. A presented `UIHostingController` this front end does not track holds a SwiftUI screen, which reports itself: its presentation labels that screen `modal`, and its dismissal labels the screen it reveals `dismiss`.

A screen that appears with no matching call gets `modal` if UIKit flags it as being presented, `push` if it flags it as moving to a parent, and otherwise `pop` or `pop_to` if screens above it left, or no type. A screen that is already current and appears again reports nothing, which covers a cancelled interactive pop or swipe-down. Calls on a container not yet in a window are ignored: a container builds its first stack before it shows.

<dl>
<dt>Gaps</dt>
<dd>The screens inside a custom container, such as a side menu, are its children, so they report nothing until they adopt <code>ScreenTrackingCustomization</code> and return <code>true</code> from <code>tracksScreen</code>. Custom containers that neither use these calls nor forward appearance callbacks report screens with no type, or not at all. A subclass that skips <code>super</code> is invisible. A view controller that loads, appears or navigates off the main thread, which UIKit does not support, runs as if uninstrumented: it reports nothing and records no span. Unverified: iPad, popovers, nested sheets, split views, page view controllers, and <code>show</code> or <code>showDetailViewController</code>. SwiftUI's private containers call the same methods, but their calls never match a UIKit screen, so they label nothing; the SwiftUI front end reports those screens.</dd>
<dt>Opting out</dt>
<dd><code>recordsNavigation: false</code> leaves the container calls unswizzled and emits no event; the stack still names the current screen. <code>uiKit: nil</code> swizzles nothing at all.</dd>
</dl>

## Instance methods

<dl>
<dt><code>ScreenInstrumentation.install(configuration:)</code> <em>Static</em></dt>
<dd>Swizzles once per process when <code>uiKit</code> is set; later calls return. Always swizzles <code>viewDidAppear(_:)</code>, <code>viewDidDisappear(_:)</code> and <code>present(_:animated:completion:)</code>; with <code>recordsTimeToFirstDraw</code>, also <code>viewDidLoad</code> and <code>viewWillAppear(_:)</code>; with <code>recordsNavigation</code>, also the push, pop and <code>setViewControllers</code> calls of <code>UINavigationController</code>, both selection setters of <code>UITabBarController</code>, and <code>UIWindow.rootViewController</code>. Call on the main thread after registering providers. To avoid swizzling, pass <code>uiKit: nil</code>.</dd>
</dl>

## Specifications

| Name                            | Kind      | Specification                                                                                                 |
| ------------------------------- | --------- | ------------------------------------------------------------------------------------------------------------- |
| `app.screen.type` = `uikit`     | Attribute | [`screen.yaml`](../../SemanticConventions/model/swift/screen.yaml)                                            |
| `app.screen.time_to_first_draw` | Span      | [`screen-spans.yaml`](../../SemanticConventions/model/swift/screen-spans.yaml), `uikit` row                   |
| `app.navigation.complete`       | Event     | [`screen.yaml`](../../SemanticConventions/model/swift/screen.yaml)                                            |
| `app.navigation.type`           | Attribute | [`screen.yaml`](../../SemanticConventions/model/swift/screen.yaml); see [Navigation types](#navigation-types) |

## Compatibility

| Platform       | Minimum | Records               | Tested on                    |
| -------------- | ------- | --------------------- | ---------------------------- |
| iOS            | 15      | Every view controller | Simulator, integration tests |
| iPadOS         | 15      | As iOS                | —                            |
| Mac Catalyst   | —       | As iOS                | —                            |
| tvOS           | 15      | As iOS                | —                            |
| visionOS       | 1       | As iOS                | —                            |
| macOS, watchOS | 12, 8   | Nothing               | Unit tests only              |
| Linux, Windows | —       | Nothing               | —                            |

Untested rows describe the code, not observed telemetry. `install` compiles everywhere. `swift test` on macOS compiles the UIKit paths out; run the [simulator suite](../docs/limits.md#running-the-tests).

## See also

- [Screen Instrumentation](../README.md)
- [SwiftUI screens](../SwiftUI/README.md)
- [Limits and testing](../docs/limits.md): skipped `super` calls, multiple windows
- [View controller lifecycle](https://developer.apple.com/documentation/uikit/uiviewcontroller#Responding-to-view-related-events)
- [`viewIsAppearing(_:)`](https://developer.apple.com/documentation/uikit/uiviewcontroller/viewisappearing(_:))
