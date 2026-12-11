using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;

namespace AGUnlock.App;

public partial class MainWindow : Window
{
    private readonly MainViewModel _vm = new();
    private bool _allowClose;

    public MainWindow()
    {
        InitializeComponent();
        DataContext = _vm;

        _vm.DiagnosticsReady += report =>
        {
            var dlg = new DiagnosticsWindow(report) { Owner = this };
            dlg.ShowDialog();
        };

        _vm.ErrorRaised += msg =>
        {
            MessageBox.Show(this, msg, "Antigravity DNS", MessageBoxButton.OK, MessageBoxImage.Warning);
        };

        _vm.UpdateReadyToRestart += () =>
        {
            _allowClose = true;
            Close();
        };

        Closing += OnWindowClosing;
    }

    private void OnLogTextChanged(object sender, TextChangedEventArgs e)
    {
        LogTextBox.ScrollToEnd();
    }

    private async void OnWindowClosing(object? sender, CancelEventArgs e)
    {
        if (_allowClose)
        {
            _vm.Dispose();
            return;
        }

        if (_vm.Active || _vm.Pins.Count > 0)
        {
            e.Cancel = true;
            await _vm.StopAsync().ConfigureAwait(true);
            _allowClose = true;
            Close();
            return;
        }

        _vm.Dispose();
    }
}
