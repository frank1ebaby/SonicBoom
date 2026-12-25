// A message with buttons that doesn't stop the app (app/AlertWindow.swift): while it is open, `boom`
// keeps being answered. An ordinary message box would block that.

using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace SonicBoom;

public sealed class MessageWindow : Window
{
    private readonly TaskCompletionSource<string> answer = new();

    /// <summary>The first button is the default one.</summary>
    public MessageWindow(string title, string text, string[] buttons)
    {
        Title = "Sonic Boom";
        FontSize = 14;
        Width = 430;
        SizeToContent = SizeToContent.Height;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Theme.Dress(this);
        AutomationProperties.SetAutomationId(this, "Message");
        AutomationProperties.SetHelpText(this, $"{title} {text}".Trim());

        var content = new StackPanel { Margin = new(22, 18, 22, 20) };
        content.Children.Add(new TextBlock { Text = title, FontSize = 18, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
        if (text.Length > 0) content.Children.Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Margin = new(0, 10, 0, 0) });
        var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 20, 0, 0) };
        foreach (var name in buttons)
        {
            var button = new Button { Content = name, MinWidth = 88, Margin = new(row.Children.Count == 0 ? 0 : 8, 0, 0, 0), IsDefault = name == buttons[0] };
            if (name == buttons[0]) button.SetResourceReference(StyleProperty, "AccentButtonStyle");
            button.Click += (_, _) => { answer.TrySetResult(name); Close(); };
            row.Children.Add(button);
        }
        content.Children.Add(row);
        Content = content;
        PreviewKeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Escape) Close(); };
        Closed += (_, _) => answer.TrySetResult("");
        Loaded += (_, _) => row.Children[0].Focus();
    }

    /// <summary>The button pressed, or "" if it was closed.</summary>
    public Task<string> AskAsync(Window owner)
    {
        Owner = owner; // stays in front of it, also of the pinned window
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Show();
        Activate();
        return answer.Task;
    }
}
