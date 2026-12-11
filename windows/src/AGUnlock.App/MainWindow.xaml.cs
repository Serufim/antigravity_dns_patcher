using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using MessageBox = System.Windows.MessageBox;

namespace AGUnlock.App;

public partial class MainWindow : Window
{
    private readonly MainViewModel _vm = new();
    private readonly TrayManager _tray;
    private bool _forceExit;
    private bool _shownTrayBalloon;

    public MainWindow()
    {
        InitializeComponent();
        DataContext = _vm;

        _tray = new TrayManager(
            onOpen: () => Dispatcher.BeginInvoke(ShowFromTray),
            onStart: () => Dispatcher.BeginInvoke(() => _ = _vm.StartAsync()),
            onStop: () => Dispatcher.BeginInvoke(() => _ = _vm.StopAsync()),
            onExit: () => Dispatcher.BeginInvoke(() => _ = ExitFromTrayAsync()));

        _vm.StateChanged += () => _tray.UpdateState(_vm.Active, _vm.Stopping, _vm.Pins.Count > 0, _vm.Message);
        _tray.UpdateState(_vm.Active, _vm.Stopping, _vm.Pins.Count > 0, _vm.Message);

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
            _forceExit = true;
            Close();
        };

        if (Environment.GetCommandLineArgs().Any(a => string.Equals(a, "--minimized", StringComparison.OrdinalIgnoreCase)))
        {
            ShowInTaskbar = false;
            WindowState = WindowState.Minimized;
            Visibility = Visibility.Hidden;
        }

        Closing += OnWindowClosing;
    }

    private void ShowFromTray()
    {
        ShowInTaskbar = true;
        Visibility = Visibility.Visible;
        Show();
        if (WindowState == WindowState.Minimized)
        {
            WindowState = WindowState.Normal;
        }
        Activate();
    }

    private async Task ExitFromTrayAsync()
    {
        _forceExit = true;
        if (_vm.Active || _vm.Pins.Count > 0)
        {
            await _vm.StopAsync().ConfigureAwait(true);
        }
        Close();
    }

    private void OnLogTextChanged(object sender, TextChangedEventArgs e)
    {
        LogTextBox.ScrollToEnd();
    }

    private async void OnWindowClosing(object? sender, CancelEventArgs e)
    {
        if (!_forceExit && (_vm.Active || _vm.Pins.Count > 0))
        {
            e.Cancel = true;
            ShowInTaskbar = false;
            Hide();
            if (!_shownTrayBalloon)
            {
                _shownTrayBalloon = true;
                _tray.ShowBalloon("AG unlock работает в трее", "DNS-пины активны. Нажми правой кнопкой по иконке для выхода.");
            }
            return;
        }

        if (_vm.Active || _vm.Pins.Count > 0)
        {
            e.Cancel = true;
            await _vm.StopAsync().ConfigureAwait(true);
            _forceExit = true;
            Close();
            return;
        }

        _tray.Dispose();
        _vm.Dispose();
    }
}
