using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using ReelCopy.Desktop;
using ReelCopy.Core;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        var app = new App();
        app.InitializeComponent();
        string output=Path.GetFullPath(args.Length>0 ? args[0] : "evidence/windows");
        Directory.CreateDirectory(output);
        var root=Directory.CreateTempSubdirectory("ReelCopy-gui-").FullName;
        var window = new MainWindow(root) {ShowInTaskbar=false, ShowActivated=false, WindowStartupLocation=WindowStartupLocation.Manual,
            Left=-12000, Top=-12000, Width=1280, Height=827};
        app.DispatcherUnhandledException += (_,e) => { Console.Error.WriteLine(e.Exception); Environment.Exit(2); };
        window.ContentRendered+= OnShown;
        try
        {
            int result=app.Run(window);
            if (result==0)
            {
                var settings=File.ReadAllText(Path.Combine(root,"preferences.json"));
                if (!settings.Contains("\"VerifyTwice\":true") || settings.Contains("A001"))
                    throw new Exception("preferences not persisted or path leaked");
                Console.WriteLine("Preference persistence and path isolation passed");
            }
            return result;
        }
        finally
        {
            if (Path.GetDirectoryName(Path.GetFullPath(root))==Path.TrimEndingDirectorySeparator(Path.GetTempPath())
                && Path.GetFileName(root).StartsWith("ReelCopy-gui-") && Directory.Exists(root))
                Directory.Delete(root,true);
        }

        async Task Capture(string name)
        {
            await Task.Delay(300);
            window.UpdateLayout();
            await window.Dispatcher.InvokeAsync(()=>{},DispatcherPriority.ApplicationIdle);
            var view=window.Shell;
            var image=new RenderTargetBitmap((int)view.ActualWidth,(int)view.ActualHeight,96,96,PixelFormats.Pbgra32);
            image.Render(view);
            var png=new PngBitmapEncoder();
            png.Frames.Add(BitmapFrame.Create(image));
            using var file=File.Create(Path.Combine(output,name+".png"));
            png.Save(file);
            Console.WriteLine(name);
        }

        async void OnShown(object? sender,EventArgs e)
        {
            window.ContentRendered-=OnShown;
            try
            {
                await Capture("01-empty");
                string input=Directory.CreateDirectory(Path.Combine(root,"A001")).FullName;
                string dest=Directory.CreateDirectory(Path.Combine(root,"备份盘")).FullName;
                for (int i=0;i<14;i++)
                {
                    var data=new byte[480*270*3];
                    for(int y=0;y<270;y++)
                    for(int x=0;x<480;x++)
                    {
                        int idx=(y*480+x)*3;
                        data[idx]=(byte)((x*255/480+i*19)%256);
                        data[idx+1]=(byte)(y*255/270);
                        data[idx+2]=(byte)(i*17);
                    }
                    string path=Path.Combine(input,$"A001_{i+1:0000}.jpg");
                    var frame=BitmapSource.Create(480,270,96,96,PixelFormats.Bgr24,null,data,480*3);
                    var jpg=new JpegBitmapEncoder();
                    var meta=new BitmapMetadata("jpg"){DateTaken=new DateTime(2026,12,21,8+i/4*3,i*3,i).ToString("s")};
                    jpg.Frames.Add(BitmapFrame.Create(frame,null,meta,null));
                    using(var file=File.Create(path)) jpg.Save(file);
                    File.SetLastWriteTime(path,new DateTime(2025,1,1,0,0,0));
                    if (i==0 && WindowsMedia.DateTaken(path,Kind.Photo)?.Year!=2026) throw new Exception("EXIF DateTaken");
                }
                await window.OpenSource(input);
                window.SetDestination(dest,false);
                window.Project.Text="测试拍摄";
                await Task.Delay(900);
                await Capture("02-library");
                if (!window.StartButton.IsEnabled || window.MediaRows.Items.Count==0) throw new Exception(window.Notice.Text);
                window.Width=1020; window.Height=620;
                await Capture("03-small");
                window.Width=1280;window.Height=827;
                window.Search.Text="0001";
                await Task.Delay(300);
                if (window.MediaRows.Items.Count!=1) throw new Exception("filter");
                window.Search.Clear(); await Task.Delay(300);
                for (int i=0;i<2;i++)
                {
                    window.ImportTab.IsChecked=true;
                    window.StartButton.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    for (int t=0;t<160;t++)
                    {
                        if (Directory.Exists(Path.Combine(root,"reports")) &&
                            Directory.GetFiles(Path.Combine(root,"reports"),"*.json").Length>i) break;
                        await Task.Delay(100);
                    }
                }
                await Capture("04-jobs");
                var logs=Directory.EnumerateFiles(Path.Combine(root,"reports"),"*.json").Select(History.Load).OfType<Report>().ToList();
                if (logs.Count!=2||logs.Sum(x=>x.Copied)!=14||logs.Sum(x=>x.Skipped)!=14||logs.Any(x=>!x.Complete))
                    throw new Exception("bad reports");
                window.HistoryTab.IsChecked=true;
                await Capture("05-history");
                window.Strict.IsChecked = true;
                Console.WriteLine("UI smoke test passed");
                app.Shutdown(0);
            }
            catch (Exception ex) { Console.Error.WriteLine(ex); app.Shutdown(1); }
        }
    }
}
