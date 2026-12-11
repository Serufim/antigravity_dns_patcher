using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Input;
using System.Windows.Threading;
using AGUnlock.Core;
using Application = System.Windows.Application;
using Clipboard = System.Windows.Clipboard;

namespace AGUnlock.App;

public sealed class RelayCommand : ICommand
{
    private readonly Action<object?> _execute;
    private readonly Func<object?, bool>? _canExecute;

    public RelayCommand(Action<object?> execute, Func<object?, bool>? canExecute = null)
    {
        _execute = execute;
        _canExecute = canExecute;
    }

    public event EventHandler? CanExecuteChanged;
    public bool CanExecute(object? parameter) => _canExecute?.Invoke(parameter) ?? true;
    public void Execute(object? parameter) => _execute(parameter);
    public void RaiseCanExecuteChanged() => CanExecuteChanged?.Invoke(this, EventArgs.Empty);
}

public sealed class ProviderItemViewModel : INotifyPropertyChanged
{
    public DnsProvider Provider { get; }
    private string _statusText;
    private bool _isChecking;

    public ProviderItemViewModel(DnsProvider provider)
    {
        Provider = provider;
        _statusText = provider.OriginDescription;
    }

    public string Id => Provider.Id;
    public string Url => Provider.Url;
    public bool Custom => Provider.Custom;

    public string StatusText
    {
        get => _statusText;
        set { if (_statusText != value) { _statusText = value; OnPropertyChanged(); } }
    }

    public bool IsChecking
    {
        get => _isChecking;
        set { if (_isChecking != value) { _isChecking = value; OnPropertyChanged(); } }
    }

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? name = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}

public sealed class ProviderOption
{
    public string Id { get; init; } = string.Empty;
    public string Display { get; init; } = string.Empty;
}

public sealed class MainViewModel : INotifyPropertyChanged, IDisposable
{
    private readonly ProviderStore _store = new();
    private readonly IDirectHttpClient _http = new DirectHttpClient();
    private readonly INetworkProvider _network = new WindowsNetworkProvider();
    private readonly DispatcherTimer _pollTimer;
    private readonly DispatcherTimer _updateTimer;
    private CancellationTokenSource? _watchCts;
    private Task? _watchTask;

    private string _selectedProviderId = string.Empty;
    private string _customInput = string.Empty;
    private string _log = string.Empty;
    private string _message = "Пины выключены";
    private string _error = string.Empty;
    private string _syncSummary = string.Empty;
    private string _modelHealthText = string.Empty;
    private string _modelHealthKind = string.Empty;
    private UpdateInfo? _availableUpdate;
    private bool _checkingUpdate;
    private bool _updatingApp;
    private string _updateCheckStatus = string.Empty;
    private bool _active;
    private bool _stopping;
    private bool _probingAll;
    private bool _syncing;
    private bool _diagnosing;
    private bool _helperInstalled;
    private bool _helperReady;
    private bool _helperBundled;
    private bool _helperBusy;
    private bool _copiedCommand;
    private bool _autoStartEnabled;
    private IReadOnlyDictionary<string, string> _pins = new Dictionary<string, string>();

    public ObservableCollection<ProviderItemViewModel> Sources { get; } = [];
    public ObservableCollection<ProviderOption> PickerOptions { get; } = [];

    public event PropertyChangedEventHandler? PropertyChanged;
    public event Action<string>? DiagnosticsReady;
    public event Action<string>? ErrorRaised;
    public event Action? UpdateReadyToRestart;
    public event Action? StateChanged;

    public MainViewModel()
    {
        StartCommand = new RelayCommand(_ => _ = StartAsync(), _ => !Active && !Stopping);
        StopCommand = new RelayCommand(_ => _ = StopAsync(), _ => !Stopping && (Active || Pins.Count > 0));
        OpenAntigravityCommand = new RelayCommand(_ => OpenAntigravity());
        DiagnoseCommand = new RelayCommand(_ => _ = DiagnoseAsync(), _ => !Diagnosing);
        CheckAllCommand = new RelayCommand(_ => _ = CheckAllAsync(), _ => !ProbingAll && Sources.Count > 0);
        SyncOnlineCommand = new RelayCommand(_ => _ = SyncOnlineAsync(), _ => !Syncing && !Active && !Stopping);
        AddCustomCommand = new RelayCommand(_ => EditCustom(remove: false, CustomInput), _ => !string.IsNullOrWhiteSpace(CustomInput) && !Active && !Stopping);
        RemoveCustomCommand = new RelayCommand(p => { if (p is ProviderItemViewModel vm) EditCustom(remove: true, vm.Url); }, _ => !Active && !Stopping);
        CheckOneCommand = new RelayCommand(p => { if (p is ProviderItemViewModel vm) _ = CheckProviderAsync(vm); }, p => p is ProviderItemViewModel vm && !vm.IsChecking);
        InstallServiceCommand = new RelayCommand(_ => _ = InstallServiceAsync(), _ => HelperBundled && !HelperBusy && !Active && !Stopping);
        UninstallServiceCommand = new RelayCommand(_ => _ = UninstallServiceAsync(), _ => !HelperBusy && !Active && !Stopping);
        CopyInstallCommand = new RelayCommand(_ => _ = CopyCommandAsync());
        CheckUpdatesCommand = new RelayCommand(_ => _ = CheckUpdatesAsync(manual: true), _ => !CheckingUpdate && !UpdatingApp);
        ApplyUpdateCommand = new RelayCommand(_ => _ = ApplyUpdateAsync(), _ => AvailableUpdate != null && !UpdatingApp && !Stopping);
        OpenReleaseNotesCommand = new RelayCommand(_ => OpenReleaseNotes(), _ => AvailableUpdate != null);

        _autoStartEnabled = AutoStartManager.IsEnabled();
        RefreshProviders();
        _ = RefreshHelperStatusAsync();
        PollHosts();

        _pollTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.5) };
        _pollTimer.Tick += (_, _) => PollHosts();
        _pollTimer.Start();

        _updateTimer = new DispatcherTimer { Interval = TimeSpan.FromHours(8) };
        _updateTimer.Tick += (_, _) => _ = CheckUpdatesAsync(manual: false);
        _updateTimer.Start();

        _ = CheckUpdatesAfterStartupAsync();
    }

    public RelayCommand StartCommand { get; }
    public RelayCommand StopCommand { get; }
    public RelayCommand OpenAntigravityCommand { get; }
    public RelayCommand DiagnoseCommand { get; }
    public RelayCommand CheckAllCommand { get; }
    public RelayCommand SyncOnlineCommand { get; }
    public RelayCommand AddCustomCommand { get; }
    public RelayCommand RemoveCustomCommand { get; }
    public RelayCommand CheckOneCommand { get; }
    public RelayCommand InstallServiceCommand { get; }
    public RelayCommand UninstallServiceCommand { get; }
    public RelayCommand CopyInstallCommand { get; }
    public RelayCommand CheckUpdatesCommand { get; }
    public RelayCommand ApplyUpdateCommand { get; }
    public RelayCommand OpenReleaseNotesCommand { get; }

    public string AppVersionDisplay => $"v{AppUpdater.CurrentVersion}";

    public UpdateInfo? AvailableUpdate
    {
        get => _availableUpdate;
        private set
        {
            if (!Equals(_availableUpdate, value))
            {
                _availableUpdate = value;
                OnPropertyChanged();
                OnPropertyChanged(nameof(HasAvailableUpdate));
                OnPropertyChanged(nameof(UpdateBannerText));
                RaiseAllCommands();
            }
        }
    }

    public bool HasAvailableUpdate => _availableUpdate != null;
    public string UpdateBannerText => _availableUpdate == null ? string.Empty : $"Доступна версия v{_availableUpdate.Version}";

    public bool CheckingUpdate
    {
        get => _checkingUpdate;
        private set { if (_checkingUpdate != value) { _checkingUpdate = value; OnPropertyChanged(); OnPropertyChanged(nameof(CheckUpdatesButtonText)); RaiseAllCommands(); } }
    }

    public string CheckUpdatesButtonText => CheckingUpdate ? "Проверяем…" : "Проверить обновления";

    public bool UpdatingApp
    {
        get => _updatingApp;
        private set { if (_updatingApp != value) { _updatingApp = value; OnPropertyChanged(); OnPropertyChanged(nameof(ApplyUpdateButtonText)); RaiseAllCommands(); } }
    }

    public string ApplyUpdateButtonText => UpdatingApp ? "Обновление…" : "Обновить сейчас";

    public string UpdateCheckStatus
    {
        get => _updateCheckStatus;
        private set { if (_updateCheckStatus != value) { _updateCheckStatus = value; OnPropertyChanged(); OnPropertyChanged(nameof(HasUpdateCheckStatus)); } }
    }

    public bool HasUpdateCheckStatus => !string.IsNullOrEmpty(_updateCheckStatus);

    public string ModelHealthText
    {
        get => _modelHealthText;
        private set { if (_modelHealthText != value) { _modelHealthText = value; OnPropertyChanged(); OnPropertyChanged(nameof(HasModelHealth)); } }
    }

    public bool HasModelHealth => !string.IsNullOrEmpty(_modelHealthText);
    public bool IsModelHealthOk => _modelHealthKind == "ok";
    public bool IsModelHealthWarn => _modelHealthKind == "warn";

    private void SetModelHealth(string text, string kind)
    {
        _modelHealthKind = kind;
        _modelHealthText = text;
        OnPropertyChanged(nameof(ModelHealthText));
        OnPropertyChanged(nameof(HasModelHealth));
        OnPropertyChanged(nameof(IsModelHealthOk));
        OnPropertyChanged(nameof(IsModelHealthWarn));
    }

    public string SelectedProviderId
    {
        get => _selectedProviderId;
        set { if (_selectedProviderId != value) { _selectedProviderId = value; OnPropertyChanged(); } }
    }

    public string CustomInput
    {
        get => _customInput;
        set { if (_customInput != value) { _customInput = value; OnPropertyChanged(); AddCustomCommand.RaiseCanExecuteChanged(); } }
    }

    public string Log
    {
        get => _log;
        private set { if (_log != value) { _log = value; OnPropertyChanged(); OnPropertyChanged(nameof(DisplayLog)); } }
    }

    public string DisplayLog => string.IsNullOrEmpty(_log) ? "После включения здесь появится журнал." : _log;

    public string Message
    {
        get => _message;
        private set { if (_message != value) { _message = value; OnPropertyChanged(); StateChanged?.Invoke(); } }
    }

    public string SyncSummary
    {
        get => _syncSummary;
        private set { if (_syncSummary != value) { _syncSummary = value; OnPropertyChanged(); OnPropertyChanged(nameof(HasSyncSummary)); } }
    }

    public bool HasSyncSummary => !string.IsNullOrEmpty(_syncSummary);

    public bool Active
    {
        get => _active;
        private set { if (_active != value) { _active = value; OnPropertyChanged(); OnPropertyChanged(nameof(CanEditProviders)); RaiseAllCommands(); } }
    }

    public bool Stopping
    {
        get => _stopping;
        private set { if (_stopping != value) { _stopping = value; OnPropertyChanged(); OnPropertyChanged(nameof(CanEditProviders)); RaiseAllCommands(); } }
    }

    public bool AutoStartEnabled
    {
        get => _autoStartEnabled;
        set
        {
            if (_autoStartEnabled == value) return;
            try
            {
                AutoStartManager.SetEnabled(value);
                _autoStartEnabled = value;
                OnPropertyChanged();
            }
            catch (Exception ex)
            {
                SetError($"Не удалось изменить автозапуск: {ex.Message}");
                OnPropertyChanged();
            }
        }
    }

    public bool ProbingAll
    {
        get => _probingAll;
        private set { if (_probingAll != value) { _probingAll = value; OnPropertyChanged(); OnPropertyChanged(nameof(CheckAllButtonText)); RaiseAllCommands(); } }
    }

    public string CheckAllButtonText => ProbingAll ? "Проверяем все…" : "Проверить все";

    public bool Syncing
    {
        get => _syncing;
        private set { if (_syncing != value) { _syncing = value; OnPropertyChanged(); OnPropertyChanged(nameof(SyncButtonText)); RaiseAllCommands(); } }
    }

    public string SyncButtonText => Syncing ? "Обновление…" : "Обновить DNS из сети";

    public bool Diagnosing
    {
        get => _diagnosing;
        private set { if (_diagnosing != value) { _diagnosing = value; OnPropertyChanged(); RaiseAllCommands(); } }
    }

    public bool HelperInstalled
    {
        get => _helperInstalled;
        private set { if (_helperInstalled != value) { _helperInstalled = value; OnPropertyChanged(); NotifyHelperBanner(); } }
    }

    public bool HelperReady
    {
        get => _helperReady;
        private set { if (_helperReady != value) { _helperReady = value; OnPropertyChanged(); NotifyHelperBanner(); } }
    }

    public bool HelperBundled
    {
        get => _helperBundled;
        private set { if (_helperBundled != value) { _helperBundled = value; OnPropertyChanged(); RaiseAllCommands(); } }
    }

    public bool HelperBusy
    {
        get => _helperBusy;
        private set { if (_helperBusy != value) { _helperBusy = value; OnPropertyChanged(); RaiseAllCommands(); } }
    }

    public bool CopiedCommand
    {
        get => _copiedCommand;
        private set { if (_copiedCommand != value) { _copiedCommand = value; OnPropertyChanged(); OnPropertyChanged(nameof(CopyCommandText)); } }
    }

    public string CopyCommandText => CopiedCommand ? "Скопировано!" : "Скопировать команду";

    public bool ShowUpdateBanner => HelperInstalled && !HelperReady;
    public bool ShowOffBanner => !HelperInstalled && !HelperReady;

    public IReadOnlyDictionary<string, string> Pins
    {
        get => _pins;
        private set { if (!ReferenceEquals(_pins, value)) { _pins = value; OnPropertyChanged(); RaiseAllCommands(); } }
    }

    private void NotifyHelperBanner()
    {
        OnPropertyChanged(nameof(ShowUpdateBanner));
        OnPropertyChanged(nameof(ShowOffBanner));
        RaiseAllCommands();
    }

    private void RaiseAllCommands()
    {
        StartCommand.RaiseCanExecuteChanged();
        StopCommand.RaiseCanExecuteChanged();
        DiagnoseCommand.RaiseCanExecuteChanged();
        CheckAllCommand.RaiseCanExecuteChanged();
        SyncOnlineCommand.RaiseCanExecuteChanged();
        AddCustomCommand.RaiseCanExecuteChanged();
        RemoveCustomCommand.RaiseCanExecuteChanged();
        CheckOneCommand.RaiseCanExecuteChanged();
        InstallServiceCommand.RaiseCanExecuteChanged();
        UninstallServiceCommand.RaiseCanExecuteChanged();
        CheckUpdatesCommand.RaiseCanExecuteChanged();
        ApplyUpdateCommand.RaiseCanExecuteChanged();
        OpenReleaseNotesCommand.RaiseCanExecuteChanged();
        StateChanged?.Invoke();
    }

    public bool CanEditProviders => !Active && !Stopping;

    private void AppendLog(string text)
    {
        var line = $"[{DateTime.Now:HH:mm:ss}] {text}\n";
        var combined = _log + line;
        Log = combined.Length > 24_000 ? combined[^24_000..] : combined;
    }

    private void SetError(string msg)
    {
        _error = msg;
        if (!string.IsNullOrEmpty(msg))
        {
            ErrorRaised?.Invoke(msg);
        }
    }

    public void RefreshProviders()
    {
        try
        {
            var providers = _store.LoadProviders();
            var prevStatuses = Sources.ToDictionary(s => s.Id, s => s.StatusText, StringComparer.Ordinal);
            Sources.Clear();
            PickerOptions.Clear();
            PickerOptions.Add(new ProviderOption { Id = string.Empty, Display = "Автоматически — все DNS" });

            foreach (var p in providers)
            {
                var vm = new ProviderItemViewModel(p);
                if (prevStatuses.TryGetValue(p.Id, out var prev))
                {
                    vm.StatusText = prev;
                }
                Sources.Add(vm);
                PickerOptions.Add(new ProviderOption { Id = p.Id, Display = p.Url });
            }

            if (!Sources.Any(s => s.Id == SelectedProviderId))
            {
                SelectedProviderId = string.Empty;
            }
            RaiseAllCommands();
        }
        catch (Exception ex)
        {
            SetError(ex.Message);
        }
    }

    public async Task RefreshHelperStatusAsync()
    {
        var st = await HostsClient.GetHelperStatusAsync().ConfigureAwait(true);
        HelperInstalled = st.Installed;
        HelperReady = st.Ready;
        HelperBundled = st.Bundled;
    }

    private async Task InstallServiceAsync()
    {
        if (HelperBusy) return;
        HelperBusy = true;
        try
        {
            var st = await HostsClient.InstallServiceAsync().ConfigureAwait(true);
            HelperInstalled = st.Installed;
            HelperReady = st.Ready;
            HelperBundled = st.Bundled;
            if (!st.Ready)
            {
                SetError("Служба установлена, но не ответила по Named Pipe.");
            }
        }
        catch (Exception ex)
        {
            SetError(ex.Message);
        }
        finally
        {
            HelperBusy = false;
        }
    }

    private async Task UninstallServiceAsync()
    {
        if (HelperBusy) return;
        HelperBusy = true;
        try
        {
            var st = await HostsClient.UninstallServiceAsync().ConfigureAwait(true);
            HelperInstalled = st.Installed;
            HelperReady = st.Ready;
            HelperBundled = st.Bundled;
        }
        catch (Exception ex)
        {
            SetError(ex.Message);
        }
        finally
        {
            HelperBusy = false;
        }
    }

    private async Task CopyCommandAsync()
    {
        Clipboard.SetText(HostsClient.GetManualInstallCommand());
        CopiedCommand = true;
        await Task.Delay(2000).ConfigureAwait(true);
        CopiedCommand = false;
    }

    private async Task DiagnoseAsync()
    {
        Diagnosing = true;
        try
        {
            var text = await Task.Run(() => AntigravityDiagnostics.InspectInstallation()).ConfigureAwait(true);
            DiagnosticsReady?.Invoke(text);
        }
        finally
        {
            Diagnosing = false;
        }
    }

    private void OpenAntigravity()
    {
        var exe = AntigravityDiagnostics.FindAntigravityExecutable();
        if (exe == null)
        {
            SetError("Antigravity не найден в стандартных папках установки Windows.");
            return;
        }
        try
        {
            Process.Start(new ProcessStartInfo { FileName = exe, UseShellExecute = true });
        }
        catch (Exception ex)
        {
            SetError(ex.Message);
        }
    }

    private void EditCustom(bool remove, string url)
    {
        try
        {
            _store.SaveCustom(url, remove);
            if (!remove) CustomInput = string.Empty;
            _autoStartEnabled = AutoStartManager.IsEnabled();
        RefreshProviders();
        }
        catch (Exception ex)
        {
            SetError(ex.Message);
        }
    }

    private async Task CheckProviderAsync(ProviderItemViewModel item)
    {
        item.IsChecking = true;
        item.StatusText = "Проверяем DNS, TLS и API…";
        RaiseAllCommands();
        try
        {
            var net = await _network.CaptureAsync("auto").ConfigureAwait(true);
            var ranges = await DnsEngine.LoadGoogleRangesAsync(net, _http).ConfigureAwait(true);
            var refs = await DnsEngine.ResolveReferencesAsync(Constants.DesktopDomains, net, _http).ConfigureAwait(true);
            var res = await DnsEngine.ProbeProviderAsync(item.Provider, net, refs, ranges, _http, stable: true).ConfigureAwait(true);
            item.StatusText = res.Message;
        }
        catch (Exception ex)
        {
            item.StatusText = "✕ " + ex.Message;
        }
        finally
        {
            item.IsChecking = false;
            RaiseAllCommands();
        }
    }

    private async Task CheckAllAsync()
    {
        if (ProbingAll || Sources.Count == 0) return;
        ProbingAll = true;
        var items = Sources.ToList();
        foreach (var item in items)
        {
            item.IsChecking = true;
            item.StatusText = "Проверяем…";
        }
        try
        {
            var net = await _network.CaptureAsync("auto").ConfigureAwait(true);
            var ranges = await DnsEngine.LoadGoogleRangesAsync(net, _http).ConfigureAwait(true);
            var refs = await DnsEngine.ResolveReferencesAsync(Constants.DesktopDomains, net, _http).ConfigureAwait(true);
            var cache = new HostResolveCache();

            await Task.WhenAll(items.Select(async item =>
            {
                try
                {
                    var res = await DnsEngine.ProbeProviderAsync(item.Provider, net, refs, ranges, _http, cache, stable: false).ConfigureAwait(true);
                    item.StatusText = res.Message;
                }
                catch (Exception ex)
                {
                    item.StatusText = "✕ " + ex.Message;
                }
                finally
                {
                    item.IsChecking = false;
                }
            })).ConfigureAwait(true);
        }
        catch (Exception ex)
        {
            foreach (var item in items) item.IsChecking = false;
            SetError(ex.Message);
        }
        finally
        {
            ProbingAll = false;
        }
    }

    private async Task SyncOnlineAsync()
    {
        if (Syncing) return;
        Syncing = true;
        SyncSummary = "Обновляем и проверяем публичные DNS…";
        try
        {
            var (rep, _) = await _store.SyncOnlineAsync(_http, _network, includeFancy: true).ConfigureAwait(true);
            _autoStartEnabled = AutoStartManager.IsEnabled();
        RefreshProviders();
            var summary = $"Обновлено: {rep.Total} DNS (из RussiaFancyLists +{rep.FancyAdded}, без Antigravity отсеяно {rep.FancySkippedGoogle})";
            if (rep.Warnings.Count > 0)
            {
                summary += " — " + string.Join("; ", rep.Warnings);
            }
            SyncSummary = summary;
        }
        catch (Exception ex)
        {
            SyncSummary = string.Empty;
            SetError(ex.Message);
        }
        finally
        {
            Syncing = false;
        }
    }

    private FileStream AcquireWatchLock()
    {
        var lockPath = Path.Combine(_store.SupportDir, "ag-v3.watch");
        try
        {
            return new FileStream(lockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        }
        catch (IOException)
        {
            throw new EngineException("Другой сеанс AG unlock уже запущен");
        }
    }

    public async Task StartAsync()
    {
        if (Active || Stopping) return;
        var chosen = string.IsNullOrEmpty(SelectedProviderId)
            ? Sources.Select(s => s.Provider).ToList()
            : Sources.Where(s => s.Id == SelectedProviderId).Select(s => s.Provider).ToList();

        if (chosen.Count == 0)
        {
            SetError("Не выбраны DNS-провайдеры");
            return;
        }

        Active = true;
        Log = string.Empty;
        SetModelHealth(string.Empty, string.Empty);
        var st = await HostsClient.GetHelperStatusAsync().ConfigureAwait(true);
        var useService = st.Ready;
        HelperInstalled = st.Installed;
        HelperReady = st.Ready;
        Message = useService ? "Запуск и поиск доступного DNS…" : "Запуск — подтверди запрос UAC";

        _watchCts = new CancellationTokenSource();
        var ct = _watchCts.Token;

        _watchTask = RunWatchLoopAsync(chosen, useService, ct);
        await _watchTask.ConfigureAwait(true);
    }

    private async Task RunWatchLoopAsync(IReadOnlyList<DnsProvider> chosen, bool useService, CancellationToken ct)
    {
        FileStream? lockStream = null;
        string? sessionToken = null;

        try
        {
            lockStream = AcquireWatchLock();
            sessionToken = await HostsClient.RunHelperAsync(["begin"], useService, ct).ConfigureAwait(true);
            AppendLog("DNS-провайдеры: " + string.Join(", ", chosen.Select(p => p.Id)));
            AppendLog("Смена выхода по новым региональным отказам включена; повторяй запрос после применения нового плана.");

            var regionMonitor = new RegionLogMonitor();
            if (regionMonitor.CurrentPath == null)
            {
                AppendLog("Лог Antigravity пока не найден; ожидаю его появления.");
            }
            else
            {
                AppendLog($"Мониторинг лога Antigravity: {regionMonitor.CurrentPath}");
            }

            NetworkSnapshot? activeNetwork = null;
            var rejected = new HashSet<string>(StringComparer.Ordinal);
            var lastDiscovery = DateTime.MinValue;
            DateTime? appliedAt = null;
            int failures = 0;

            while (!ct.IsCancellationRequested)
            {
                if (HostsManager.ReadSessionToken() != sessionToken)
                {
                    throw new EngineCancelledException("Остановлено восстановлением");
                }

                try
                {
                    var network = await _network.CaptureAsync("auto", ct).ConfigureAwait(true);
                    if (activeNetwork != network)
                    {
                        await HostsClient.RunHelperAsync(["clear", sessionToken], useService, ct).ConfigureAwait(true);
                        activeNetwork = network;
                        lastDiscovery = DateTime.MinValue;
                        appliedAt = null;
                        AppendLog($"Сеанс: {network.Mode}; физический IP {network.PhysicalSourceIp}.");
                    }

                    var currentPins = HostsManager.ReadManagedPins();
                    if (currentPins.Count > 0)
                    {
                        var logEvents = regionMonitor.Poll();
                        if (logEvents.ModelAnswered)
                        {
                            SetModelHealth("✓ Модель ответила (генерация работает)", "ok");
                            AppendLog("✓ Модель ответила (генерация работает).");
                        }
                        if (logEvents.ModelOverloaded503)
                        {
                            SetModelHealth("⚠ Модель перегружена (503) — смени модель в чате", "warn");
                            AppendLog("Запрос дошёл до Google, но модель перегружена (503) — попробуй выбрать другую модель.");
                        }
                        if (logEvents.QuotaExhausted429)
                        {
                            SetModelHealth("⚠ Квота аккаунта исчерпана (429)", "warn");
                            AppendLog("Запрос дошёл до Google, но исчерпана квота аккаунта (429).");
                        }
                        var elapsedSinceApply = appliedAt.HasValue ? (DateTime.UtcNow - appliedAt.Value).TotalSeconds : 0.0;
                        bool shouldSwitch = appliedAt.HasValue &&
                            ((logEvents.ProxyDropped && elapsedSinceApply >= 5) ||
                             (logEvents.RegionBlocked && elapsedSinceApply >= 30));
                        if (shouldSwitch)
                        {
                            foreach (var ip in currentPins.Values) rejected.Add(ip);
                            await HostsClient.RunHelperAsync(["clear", sessionToken], useService, ct).ConfigureAwait(true);
                            AppendLog(logEvents.RegionBlocked
                                ? "Новый региональный отказ в логе. Исключаю текущие адреса до конца сеанса; ищу другой выход."
                                : "Обрыв соединения через прокси в логе. Исключаю текущие адреса до конца сеанса; ищу другой выход.");
                            currentPins = new Dictionary<string, string>();
                        }
                    }

                    if (currentPins.Count > 0 && !await DnsEngine.IsPlanHealthyAsync(currentPins, network, _http, _network, ct: ct).ConfigureAwait(true))
                    {
                        await HostsClient.RunHelperAsync(["clear", sessionToken], useService, ct).ConfigureAwait(true);
                        AppendLog("Недоступные пины сняты; приложение снова использует обычный DNS.");
                        currentPins = new Dictionary<string, string>();
                    }

                    if (currentPins.Count > 0 && (DateTime.UtcNow - lastDiscovery).TotalSeconds < 600)
                    {
                        AppendLog("Текущие пины доступны. Право генерации не проверено.");
                    }
                    else
                    {
                        Dictionary<string, string>? newPlan = null;
                        try
                        {
                            newPlan = await DnsEngine.DiscoverPlanAsync(
                                network,
                                chosen,
                                _http,
                                _network,
                                currentPins,
                                rejected,
                                msg => Application.Current?.Dispatcher.BeginInvoke(() => AppendLog(msg)),
                                ct: ct).ConfigureAwait(true);
                        }
                        catch (OperationCanceledException)
                        {
                            throw new EngineCancelledException("Остановлено пользователем");
                        }
                        catch (EngineCancelledException)
                        {
                            throw;
                        }
                        catch
                        {
                            if (currentPins.Count > 0 && await DnsEngine.IsPlanHealthyAsync(currentPins, network, _http, _network, ct: ct).ConfigureAwait(true))
                            {
                                AppendLog("Провайдеры недоступны; существующие пины заново проверены и пока сохранены.");
                            }
                            else
                            {
                                throw;
                            }
                        }

                        if (newPlan != null)
                        {
                            if (!await DnsEngine.IsPlanHealthyAsync(newPlan, network, _http, _network, ct: ct).ConfigureAwait(true))
                            {
                                throw new EngineException("План не прошёл итоговую проверку маршрута и API");
                            }
                            var pairs = newPlan.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv => $"{kv.Key}={kv.Value}");
                            await HostsClient.RunHelperAsync(["apply", sessionToken, .. pairs], useService, ct).ConfigureAwait(true);
                            if (!MapsEqual(newPlan, currentPins))
                            {
                                appliedAt = DateTime.UtcNow;
                                regionMonitor.Reset();
                            }
                            lastDiscovery = DateTime.UtcNow;
                            var summary = string.Join(", ", newPlan.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv => $"{kv.Key} → {kv.Value}"));
                            AppendLog($"Применён план: {summary}");
                            AppendLog("Проверь запрос в Antigravity; при старых соединениях перезапусти приложение.");
                        }
                    }

                    failures = 0;
                }
                catch (OperationCanceledException)
                {
                    throw new EngineCancelledException("Остановлено пользователем");
                }
                catch (EngineCancelledException)
                {
                    throw;
                }
                catch (Exception ex)
                {
                    try { await HostsClient.RunHelperAsync(["clear", sessionToken], useService, CancellationToken.None).ConfigureAwait(true); } catch { }
                    failures++;
                    AppendLog($"Пины сняты/не установлены: {ex.Message}");
                }

                PollHosts();

                double delaySec = Math.Min(15.0 * Math.Pow(2.0, Math.Min(failures, 4)), 120.0);
                var until = DateTime.UtcNow.AddSeconds(delaySec);
                while (DateTime.UtcNow < until)
                {
                    ct.ThrowIfCancellationRequested();
                    if (HostsManager.ReadSessionToken() != sessionToken)
                    {
                        throw new EngineCancelledException("Остановлено восстановлением");
                    }
                    await Task.Delay(250, ct).ConfigureAwait(true);
                }
            }
        }
        catch (OperationCanceledException)
        {
            AppendLog("Сеанс остановлен пользователем.");
        }
        catch (EngineCancelledException ex)
        {
            AppendLog(ex.Message);
        }
        catch (Exception ex)
        {
            if (!Stopping) SetError(ex.Message);
            AppendLog($"ОШИБКА: {ex.Message}");
        }
        finally
        {
            if (sessionToken != null)
            {
                try
                {
                    await HostsClient.RunHelperAsync(["finish", sessionToken], useService, CancellationToken.None).ConfigureAwait(true);
                }
                catch (Exception ex)
                {
                    AppendLog($"Не удалось снять пины: {ex.Message}");
                }
            }
            lockStream?.Dispose();
            AppendLog("Сеанс завершён; его DNS-пины сняты.");
            Active = false;
            Stopping = false;
            _watchTask = null;
            PollHosts();
        }
    }

    public async Task<bool> StopAsync()
    {
        if (Stopping) return false;
        Stopping = true;
        Message = "Отключаем и снимаем пины…";

        var runningTask = _watchTask;
        _watchCts?.Cancel();
        if (runningTask != null)
        {
            try { await runningTask.ConfigureAwait(true); } catch { }
        }

        var remaining = HostsManager.ReadManagedPins();
        if (remaining.Count > 0)
        {
            try
            {
                await HostsClient.RunHelperAsync(["recover"], HelperReady, CancellationToken.None).ConfigureAwait(true);
            }
            catch (Exception ex)
            {
                Stopping = false;
                SetError(ex.Message);
                PollHosts();
                return false;
            }
        }

        Stopping = false;
        Active = false;
        SetModelHealth(string.Empty, string.Empty);
        PollHosts();
        return true;
    }

    private async Task CheckUpdatesAfterStartupAsync()
    {
        await Task.Delay(2000).ConfigureAwait(true);
        await CheckUpdatesAsync(manual: false).ConfigureAwait(true);
    }

    public async Task CheckUpdatesAsync(bool manual)
    {
        if (CheckingUpdate || UpdatingApp) return;
        CheckingUpdate = true;
        if (manual) UpdateCheckStatus = "Проверяем релизы на GitHub…";
        try
        {
            var info = await AppUpdater.CheckLatestReleaseAsync(AppUpdater.CurrentVersion).ConfigureAwait(true);
            AvailableUpdate = info;
            if (info != null)
            {
                UpdateCheckStatus = string.Empty;
            }
            else if (manual)
            {
                UpdateCheckStatus = $"Установлена актуальная версия ({AppVersionDisplay}).";
            }
        }
        catch (Exception ex)
        {
            if (manual)
            {
                UpdateCheckStatus = string.Empty;
                SetError($"Не удалось проверить обновления: {ex.Message}");
            }
        }
        finally
        {
            CheckingUpdate = false;
        }
    }

    private async Task ApplyUpdateAsync()
    {
        var info = AvailableUpdate;
        if (info == null || UpdatingApp) return;
        UpdatingApp = true;
        try
        {
            if (Active || Pins.Count > 0)
            {
                var stopped = await StopAsync().ConfigureAwait(true);
                if (!stopped)
                {
                    UpdatingApp = false;
                    return;
                }
            }
            UpdateCheckStatus = $"Скачиваем и проверяем SHA-256 v{info.Version}…";
            await UpdateApplier.DownloadAndStageUpdateAsync(info).ConfigureAwait(true);
            UpdateReadyToRestart?.Invoke();
        }
        catch (Exception ex)
        {
            UpdateCheckStatus = string.Empty;
            SetError($"Ошибка обновления: {ex.Message}");
            UpdatingApp = false;
        }
    }

    private void OpenReleaseNotes()
    {
        var url = AvailableUpdate?.ReleaseUrl;
        if (string.IsNullOrWhiteSpace(url)) return;
        try
        {
            Process.Start(new ProcessStartInfo { FileName = url, UseShellExecute = true });
        }
        catch (Exception ex)
        {
            SetError(ex.Message);
        }
    }

    public void PollHosts()
    {
        var current = HostsManager.ReadManagedPins();
        Pins = current;
        if (Stopping) return;
        if (current.Count == 0)
        {
            Message = Active ? "Сеанс запущен / ищем доступный DNS" : "Пины выключены";
        }
        else
        {
            Message = "Пины включены: " + string.Join(", ", current.Values.Distinct().OrderBy(v => v, StringComparer.Ordinal));
        }
    }

    private static bool MapsEqual(IReadOnlyDictionary<string, string> a, IReadOnlyDictionary<string, string> b)
        => a.Count == b.Count && a.All(kv => b.TryGetValue(kv.Key, out var v) && v == kv.Value);

    private void OnPropertyChanged([CallerMemberName] string? name = null)
        => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    public void Dispose()
    {
        _pollTimer.Stop();
        _updateTimer.Stop();
        _watchCts?.Cancel();
        _watchCts?.Dispose();
    }
}
