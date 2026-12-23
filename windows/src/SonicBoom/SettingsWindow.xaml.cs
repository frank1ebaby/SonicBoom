using System.Windows;

namespace SonicBoom;

public partial class SettingsWindow : Window
{
    private readonly AppModel model;

    public SettingsWindow(AppModel model)
    {
        this.model = model;
        DataContext = model;
        InitializeComponent();
        Theme.Dress(this);
        Loaded += (_, _) => Key.Focus();
    }

    private async void Save(object sender, RoutedEventArgs e)
    {
        if (Key.Password.Trim().Length == 0) return;
        await model.SaveKeyAsync(Key.Password.Trim());
        Key.Clear();
    }

    private void Test(object sender, RoutedEventArgs e) => model.TestKey();
    private async void Remove(object sender, RoutedEventArgs e) => await model.SaveKeyAsync(null);
}
