// A tiny desktop app the probe installs as an MSIX. It shows a window with one text box,
// opens a file passed on the command line (file-type activation), and can send a toast.
using System;
using System.IO;
using System.Threading;
using System.Windows.Forms;
using Windows.UI.Notifications;

static class Program
{
    const string LogDir = @"C:\winapp-probe";

    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            Directory.CreateDirectory(LogDir);
            File.AppendAllText(Path.Combine(LogDir, "launches.log"),
                $"{DateTime.UtcNow:o} pid={Environment.ProcessId} args={string.Join(" | ", args)}{Environment.NewLine}");
        }
        catch { }

        if (args.Length >= 2 && args[0] == "--toast")
        {
            var xml = ToastNotificationManager.GetTemplateContent(ToastTemplateType.ToastText02);
            var texts = xml.GetElementsByTagName("text");
            texts[0].AppendChild(xml.CreateTextNode("Winapp probe"));
            texts[1].AppendChild(xml.CreateTextNode(args[1]));
            ToastNotificationManager.CreateToastNotifier().Show(new ToastNotification(xml));
            Thread.Sleep(3000);
            return 0;
        }

        var text = "";
        if (args.Length >= 1 && File.Exists(args[0])) text = File.ReadAllText(args[0]);

        Application.EnableVisualStyles();
        var form = new Form { Text = "Winapp Probe", Width = 640, Height = 400 };
        var box = new TextBox
        {
            Multiline = true,
            Dock = DockStyle.Fill,
            Name = "ProbeText",
            AccessibleName = "Probe text",
            Text = text,
        };
        form.Controls.Add(box);
        Application.Run(form);
        return 0;
    }
}
