// Settings (Ctrl+,): keys, voices, the boom command and updates.

using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;

namespace SonicBoom;

public partial class SettingsWindow : Window
{
    public enum Tab { Providers, Voices, General, Updates }

    private readonly AppModel model;
    private readonly List<Section> sections;

    public SettingsWindow(AppModel model)
    {
        this.model = model;
        DataContext = model;
        InitializeComponent();
        Theme.Dress(this);
        Height = Math.Min(Height, SystemParameters.WorkArea.Height - 40);

        var providers = new ProviderSection[]
        {
            new(model, EngineKind.Cloud, "Doubao (Volcengine)",
                "Use an API key from the Volcengine console. One key works for both Doubao and Doubao (legacy); the resource ID is used by Doubao (legacy) only.",
                ("Test", EngineKind.Doubao), ("Test Legacy", EngineKind.Cloud)),
            new(model, EngineKind.DeepSeek, "DeepSeek", null, ("Test", EngineKind.DeepSeek)),
            new(model, EngineKind.ElevenLabs, "ElevenLabs", null, ("Test", EngineKind.ElevenLabs)),
        };
        var voices = Engine.Clouds.Select(k => new VoiceSection(model, k)).ToList();
        Providers.ItemsSource = providers;
        Voices.ItemsSource = voices;
        sections = [.. providers, .. voices];
        VariableLines.Text = string.Join("\n", new[] { Credentials.DoubaoApiKey, Credentials.DoubaoResourceId, Credentials.DeepSeekApiKey, Credentials.ElevenLabsApiKey }.Select(n => $"setx {n} \"…\""));

        model.SettingsChanged += Refresh;
        model.PropertyChanged += ModelChanged;
        Closed += (_, _) => { model.SettingsChanged -= Refresh; model.PropertyChanged -= ModelChanged; };
        Loaded += (_, _) => ((UIElement)Tabs.SelectedItem).Focus();
        ShowNotes();
    }

    public void Open(Tab tab) => Tabs.SelectedIndex = (int)tab;
    private void Refresh() => sections.ForEach(s => s.Refresh());
    private void ModelChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(AppModel.ReleaseNotes)) ShowNotes();
    }

    private async void TabChanged(object sender, SelectionChangedEventArgs e)
    {
        if (e.OriginalSource != Tabs) return; // a menu inside a tab
        if (Tabs.SelectedIndex == (int)Tab.Voices) await model.NameElevenLabsVoicesAsync();
        if (Tabs.SelectedIndex == (int)Tab.Updates && model.ReleaseNotes.Count == 0) await model.CheckForUpdatesAsync();
    }

    private static T Of<T>(object sender) => (T)((FrameworkElement)sender).DataContext;

    // Keys

    /// <summary>The key box in the same section as `inside`.</summary>
    private static PasswordBox KeyBox(object inside)
    {
        var at = (DependencyObject)inside;
        while (at is not ContentPresenter { Content: ProviderSection }) at = VisualTreeHelper.GetParent(at);
        return Below(at).OfType<PasswordBox>().First();
    }
    private static IEnumerable<DependencyObject> Below(DependencyObject parent) =>
        Enumerable.Range(0, VisualTreeHelper.GetChildrenCount(parent)).Select(i => VisualTreeHelper.GetChild(parent, i)).SelectMany(c => Below(c).Prepend(c));

    private void KeyTyped(object sender, RoutedEventArgs e)
    {
        var box = (PasswordBox)sender;
        var hint = ((Grid)box.Parent).Children.OfType<Decoration>().First();
        hint.Visibility = box.Password.Length == 0 ? Visibility.Visible : Visibility.Hidden;
    }
    private void KeyEntered(object sender, KeyEventArgs e) { if (e.Key == Key.Enter) SaveKey(sender, e); }
    private async void SaveKey(object sender, RoutedEventArgs e)
    {
        var box = KeyBox(sender);
        if (await Of<ProviderSection>(sender).SaveAsync(box.Password)) box.Clear();
    }
    private void TestKey(object sender, RoutedEventArgs e) => model.TestKey(Of<ProviderSection.Test>(sender).Kind);
    private async void RemoveKey(object sender, RoutedEventArgs e) => await Of<ProviderSection>(sender).RemoveAsync();

    // Voices

    private void VoiceEntered(object sender, KeyEventArgs e) { if (e.Key == Key.Enter) AddVoice(sender, e); }
    private async void AddVoice(object sender, RoutedEventArgs e) => await Of<VoiceSection>(sender).AddAsync();
    private void RemoveVoice(object sender, RoutedEventArgs e) => Of<SavedVoice>(sender).Remove();

    /// <summary>A list inside a page takes the wheel only while it can move; then the page does.</summary>
    private void PassOnWheel(object sender, MouseWheelEventArgs e)
    {
        var list = (ScrollViewer)sender;
        if (e.Delta > 0 ? list.VerticalOffset > 0 : list.VerticalOffset < list.ScrollableHeight) return;
        e.Handled = true;
        ((UIElement)VisualTreeHelper.GetParent(list)).RaiseEvent(new MouseWheelEventArgs(e.MouseDevice, e.Timestamp, e.Delta) { RoutedEvent = MouseWheelEvent });
    }

    // General

    private void InstallBoom(object sender, RoutedEventArgs e) => model.InstallBoom(true);
    private void RemoveBoom(object sender, RoutedEventArgs e) => model.InstallBoom(false);

    // Updates

    private async void CheckNow(object sender, RoutedEventArgs e) => await model.CheckNowAsync();
    private async void UpdateNow(object sender, RoutedEventArgs e) => await model.UpdateNowAsync();
    private async void RefreshNotes(object sender, RoutedEventArgs e) => await model.CheckForUpdatesAsync();
    private void OpenReleases(object sender, RoutedEventArgs e) => Browse(Updates.ReleasesPage);

    private static void Browse(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose(); }
        catch (Win32Exception) { } // no browser
    }

    private void ShowNotes()
    {
        Notes.Children.Clear();
        TextBlock Add(string text, string style, Thickness margin)
        {
            var block = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Margin = margin };
            if (style.Length > 0) block.SetResourceReference(StyleProperty, style);
            block.Margin = margin;
            Notes.Children.Add(block);
            return block;
        }
        foreach (var release in model.ReleaseNotes)
        {
            var title = Add(release.Version + (release.Version == AppModel.CurrentVersion ? " (installed)" : ""), "Title", new(0, Notes.Children.Count == 0 ? 0 : 18, 0, 2));
            AutomationProperties.SetName(title, $"Sonic Boom {title.Text} release notes");
            foreach (var block in ReleaseNotes.Blocks(release.Notes))
            {
                if (block.Kind == ReleaseNotes.Kind.Heading) { Add(block.Text, "", new(0, 8, 0, 2)).FontWeight = FontWeights.SemiBold; continue; }
                var bullet = block.Kind == ReleaseNotes.Kind.Bullet;
                var text = Add("", "", new(bullet ? 14 : 0, 3, 0, 3));
                if (bullet) text.Inlines.Add("•  ");
                foreach (var run in ReleaseNotes.Runs(block.Text)) text.Inlines.Add(Show(run));
            }
        }
        if (model.ReleaseNotes.Count > 0) Add($"Showing the last {model.ReleaseNotes.Count} release{(model.ReleaseNotes.Count == 1 ? "" : "s")}", "Quiet", new(0, 14, 0, 0)).HorizontalAlignment = HorizontalAlignment.Center;
        if ((model.ReleaseNotesProblem ?? (model.ReleaseNotes.Count == 0 ? "Loading…" : null)) is { } problem) Add(problem, "Quiet", new(0, 4, 0, 0));
    }

    private static Inline Show(ReleaseNotes.Run run)
    {
        var text = new Run(run.Text);
        if (run.Code) text.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        if (run.Bold) text.FontWeight = FontWeights.SemiBold;
        if (run.Link is not { } link) return text;
        var hyperlink = new Hyperlink(text) { NavigateUri = new Uri(link) };
        hyperlink.RequestNavigate += (_, _) => Browse(link);
        return hyperlink;
    }
}
