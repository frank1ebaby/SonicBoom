using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Threading;

namespace SonicBoom;

public partial class MainWindow : Window
{
    private static readonly Size FullSize = new(600, 580), CompactSize = new(380, 180);
    private readonly AppModel model;
    private readonly DispatcherTimer follow, saveFrame;
    private SettingsWindow? settings;

    public MainWindow(AppModel model)
    {
        this.model = model;
        DataContext = model;
        InitializeComponent();
        Theme.Dress(this);
        // Checks for a desktop switch; it runs only while pinned.
        follow = new DispatcherTimer(TimeSpan.FromMilliseconds(300), DispatcherPriority.Background,
            (_, _) => VirtualDesktops.Follow(new WindowInteropHelper(this).Handle), Dispatcher) { IsEnabled = false };
        saveFrame = new DispatcherTimer(TimeSpan.FromMilliseconds(400), DispatcherPriority.Background, (_, _) => SaveFrame(), Dispatcher) { IsEnabled = false };
        ShowLayout(first: true);
        model.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(AppModel.Compact)) ShowLayout(first: false);
            if (e.PropertyName == nameof(AppModel.ShowsUpdateBar)) ShowUpdateBar();
        };
        model.Ask = (title, text, buttons) => new MessageWindow(title, text, buttons).AskAsync(this);
        model.ShowUpdates = () => OpenSettings(SettingsWindow.Tab.Updates);
        SourceInitialized += (_, _) => AddMenuItem();
        LocationChanged += (_, _) => FrameChanged();
        SizeChanged += (_, _) => FrameChanged();
        Closing += (_, _) => SaveFrame();
        Loaded += (_, _) => { Box.Focus(); PlaceHint(this, EventArgs.Empty); };
        InputBindings.Add(new KeyBinding(new Command(() => OpenSettings(null)), Key.OemComma, ModifierKeys.Control));
    }

    private sealed class Command(Action run) : ICommand
    {
        public event EventHandler? CanExecuteChanged { add { } remove { } }
        public bool CanExecute(object? parameter) => true;
        public void Execute(object? parameter) => run();
    }

    // The text box

    /// <summary>Enter speaks; Shift+Enter or Alt+Enter adds a line. (An input method's own Enter never gets here.)</summary>
    private void BoxKeyDown(object sender, KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key != Key.Enter) return;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) return; // the text box adds the line itself
        e.Handled = true;
        if (Keyboard.Modifiers.HasFlag(ModifierKeys.Alt)) Box.SelectedText = Environment.NewLine;
        else Send();
        if (Box.SelectionLength > 0) Box.CaretIndex = Box.SelectionStart + Box.SelectionLength;
    }

    /// <summary>Agents may "type" Enter as a line-break character instead of pressing the key: treat it as Enter.</summary>
    private void BoxTextInput(object sender, TextCompositionEventArgs e)
    {
        if (e.Text is not ("\n" or "\r" or "\r\n") || Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) return;
        e.Handled = true;
        Send();
    }

    private void Send()
    {
        model.SpeakDraft();
        Box.Focus();
    }

    /// <summary>"Press Enter ↩ to speak", in gray right after the text, so the hint never goes away.</summary>
    private void PlaceHint(object sender, EventArgs e) => Dispatcher.BeginInvoke(DispatcherPriority.Loaded, () =>
    {
        var empty = Box.Text.Length == 0;
        Hint.Text = empty ? "Type and press Enter ↩ to speak" : "Press Enter ↩ to speak";
        var end = Box.GetRectFromCharacterIndex(Box.Text.Length);
        if (end.IsEmpty) { Hint.Visibility = Visibility.Hidden; return; }
        Hint.Visibility = Visibility.Visible;
        Hint.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var left = end.X + (empty ? 2 : 8);
        var top = end.Y;
        if (left + Hint.DesiredSize.Width > Box.ActualWidth - 16) // no room on this line: the next one
        {
            left = Box.GetRectFromCharacterIndex(0).X + 2;
            top += end.Height;
        }
        Canvas.SetLeft(Hint, left);
        Canvas.SetTop(Hint, top);
    });

    private void Speak(object sender, RoutedEventArgs e) => Send();
    private void StopSpeaking(object sender, RoutedEventArgs e) => model.StopSpeaking();
    private void ClearHistory(object sender, RoutedEventArgs e) => model.ClearHistory();

    private void SkipUpdate(object sender, RoutedEventArgs e) => model.SkipUpdate();
    private async void UpdateNow(object sender, RoutedEventArgs e) => await model.UpdateNowAsync();
    private void ShowUpdateBar() => UpdateRow.Visibility = model.ShowsUpdateBar && !model.Compact ? Visibility.Visible : Visibility.Collapsed;

    // The "?" explanations

    private void ShowVoiceHelp(object sender, RoutedEventArgs e) => Explain(VoicePopup);
    private void ShowCompactHelp(object sender, RoutedEventArgs e) => Explain(CompactPopup);
    private static void Explain(Popup popup)
    {
        popup.IsOpen = true;
        ((UIElement)popup.Child).Focus(); // so a screen reader reads it, and Esc reaches it
    }
    private void ExplanationKey(object sender, KeyEventArgs e)
    {
        if (e.Key is not (Key.Escape or Key.Enter or Key.Space)) return;
        VoicePopup.IsOpen = CompactPopup.IsOpen = false;
        e.Handled = true;
    }
    private void ExplanationClosed(object sender, EventArgs e) => ((UIElement)((Popup)sender).PlacementTarget).Focus();

    // "Check for Updates…" in the title bar's own menu (right-click the title bar, or Alt+Space). On the
    // Mac it's in the app menu, which Windows doesn't have.

    private const int CheckForUpdatesItem = 0x1010;
    private void AddMenuItem()
    {
        var handle = new WindowInteropHelper(this).Handle;
        var menu = GetSystemMenu(handle, false);
        AppendMenu(menu, 0x800 /* MF_SEPARATOR */, 0, null);
        AppendMenu(menu, 0, CheckForUpdatesItem, "Check for Updates…");
        HwndSource.FromHwnd(handle)!.AddHook((nint _, int message, nint wide, nint _, ref bool handled) =>
        {
            if (message != 0x0112 /* WM_SYSCOMMAND */ || ((int)wide & 0xFFF0) != CheckForUpdatesItem) return IntPtr.Zero;
            handled = true;
            Dispatcher.InvokeAsync(model.CheckFromMenuAsync);
            return IntPtr.Zero;
        });
    }
    [DllImport("user32.dll")] private static extern nint GetSystemMenu(nint window, [MarshalAs(UnmanagedType.Bool)] bool reset);
    [DllImport("user32.dll", EntryPoint = "AppendMenuW", CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)] private static extern bool AppendMenu(nint menu, uint flags, nint id, string? text);

    private void OpenSettings(object sender, RoutedEventArgs e) => OpenSettings(null);
    private void OpenSettings(SettingsWindow.Tab? tab)
    {
        if (settings is null)
        {
            settings = new SettingsWindow(model) { Owner = this }; // owned: never hidden behind the pinned window
            settings.Closed += (_, _) => settings = null;
            settings.Show();
        }
        if (tab is { } wanted) settings.Open(wanted);
        settings.Activate();
    }

    // Compact and Pin

    private void ToggleCompact(object sender, RoutedEventArgs e)
    {
        SaveFrame();
        model.Compact = !model.Compact;
        Box.Focus();
    }

    private bool switching;

    private void ShowLayout(bool first)
    {
        switching = true;
        var compact = model.Compact;
        if (WindowState != WindowState.Normal) WindowState = WindowState.Normal;
        Visibility Only(bool when) => when ? Visibility.Visible : Visibility.Collapsed;
        SpeakRow.Visibility = VoiceRow.Visibility = Recent.Visibility = CompactButton.Visibility = CompactHelp.Visibility = SettingsButton.Visibility = Only(!compact);
        ExpandButton.Visibility = CompactSpeak.Visibility = Only(compact);
        // Compact: the text box takes the space Recent has in the full window.
        Grid.SetRow(BoxArea, compact ? 3 : 0);
        BoxArea.Height = compact ? double.NaN : 140;
        BoxArea.Margin = compact ? new Thickness(10, 10, 10, 0) : new Thickness(16, 16, 16, 0);
        StatusRow.Padding = compact ? new Thickness(10, 8, 10, 10) : new Thickness(16, 8, 16, 8);
        StatusRow.BorderThickness = new Thickness(0, compact ? 0 : 1, 0, 0);
        (MinWidth, MinHeight) = compact ? (330, 150) : (560, 500);
        ShowUpdateBar();
        Topmost = compact;
        follow.IsEnabled = compact;

        var size = compact ? CompactSize : FullSize;
        var saved = Frame(compact ? model.Store.Settings.CompactFrame : model.Store.Settings.WindowFrame);
        if (saved is { } frame) (Left, Top, Width, Height) = (frame.X, frame.Y, Math.Max(frame.Width, MinWidth), Math.Max(frame.Height, MinHeight));
        else (Width, Height) = (size.Width, size.Height); // keeps the top-left corner
        if (first && saved is null) WindowStartupLocation = WindowStartupLocation.CenterScreen;
        switching = false;
    }

    /// <summary>A saved "x y width height", unless it's nonsense or on a screen that's gone.</summary>
    private static Rect? Frame(string? text)
    {
        var numbers = (text ?? "").Split(' ').Select(n => double.TryParse(n, NumberStyles.Float, CultureInfo.InvariantCulture, out var v) && Math.Abs(v) < 1e6 ? v : -1e9).ToArray();
        if (numbers.Length != 4 || numbers[2] <= 0 || numbers[3] <= 0) return null;
        var frame = new Rect(numbers[0], numbers[1], numbers[2], numbers[3]);
        var screens = new Rect(SystemParameters.VirtualScreenLeft, SystemParameters.VirtualScreenTop,
                               SystemParameters.VirtualScreenWidth, SystemParameters.VirtualScreenHeight);
        var visible = Rect.Intersect(frame, screens);
        return !visible.IsEmpty && visible.Width >= 80 && visible.Height >= 40 ? frame : null;
    }

    private void FrameChanged()
    {
        if (switching || !IsLoaded) return;
        saveFrame.Stop();
        saveFrame.Start();
    }

    private void SaveFrame()
    {
        saveFrame.Stop();
        if (!IsLoaded || WindowState != WindowState.Normal) return;
        var frame = FormattableString.Invariant($"{Left:0.#} {Top:0.#} {ActualWidth:0.#} {ActualHeight:0.#}");
        var now = model.Store.Settings;
        model.Store.Update(model.Compact ? now with { CompactFrame = frame } : now with { WindowFrame = frame });
    }
}

/// <summary>What a "?" says, as one text for screen readers (a plain ContentControl isn't announced at all).</summary>
public sealed class Explanation : ContentControl
{
    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);
    private sealed class Peer(Explanation owner) : FrameworkElementAutomationPeer(owner)
    {
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Text;
        protected override string GetClassNameCore() => nameof(Explanation);
    }
}

/// <summary>Text for the eye only: agents and screen readers get the same words from the text box itself.</summary>
public sealed class Decoration : TextBlock
{
    protected override AutomationPeer? OnCreateAutomationPeer() => null;
}
