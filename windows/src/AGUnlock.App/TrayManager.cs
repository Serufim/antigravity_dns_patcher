using Drawing = System.Drawing;
using Forms = System.Windows.Forms;

namespace AGUnlock.App;

public sealed class TrayManager : IDisposable
{
    private readonly Forms.NotifyIcon _notifyIcon;
    private readonly Forms.ToolStripMenuItem _startItem;
    private readonly Forms.ToolStripMenuItem _stopItem;

    public TrayManager(Action onOpen, Action onStart, Action onStop, Action onExit)
    {
        Drawing.Icon? appIcon = null;
        try
        {
            var exe = Environment.ProcessPath;
            if (!string.IsNullOrWhiteSpace(exe))
            {
                appIcon = Drawing.Icon.ExtractAssociatedIcon(exe);
            }
        }
        catch
        {
            // Fallback to shield icon
        }

        var menu = new Forms.ContextMenuStrip();
        var openItem = new Forms.ToolStripMenuItem("Открыть AG unlock");
        openItem.Click += (_, _) => onOpen();

        _startItem = new Forms.ToolStripMenuItem("Включить DNS");
        _startItem.Click += (_, _) => onStart();

        _stopItem = new Forms.ToolStripMenuItem("Выключить / восстановить DNS");
        _stopItem.Click += (_, _) => onStop();

        var exitItem = new Forms.ToolStripMenuItem("Выход");
        exitItem.Click += (_, _) => onExit();

        menu.Items.Add(openItem);
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(_startItem);
        menu.Items.Add(_stopItem);
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(exitItem);

        _notifyIcon = new Forms.NotifyIcon
        {
            Icon = appIcon ?? Drawing.SystemIcons.Shield,
            Text = "AG unlock",
            Visible = true,
            ContextMenuStrip = menu,
        };
        _notifyIcon.DoubleClick += (_, _) => onOpen();
    }

    public void UpdateState(bool active, bool stopping, bool hasPins, string message)
    {
        _startItem.Enabled = !active && !stopping;
        _stopItem.Enabled = !stopping && (active || hasPins);
        var tip = $"AG unlock — {message}";
        _notifyIcon.Text = tip.Length > 63 ? tip[..63] : tip;
    }

    public void ShowBalloon(string title, string text)
    {
        _notifyIcon.ShowBalloonTip(3000, title, text, Forms.ToolTipIcon.Info);
    }

    public void Dispose()
    {
        _notifyIcon.Visible = false;
        _notifyIcon.ContextMenuStrip?.Dispose();
        _notifyIcon.Dispose();
    }
}
