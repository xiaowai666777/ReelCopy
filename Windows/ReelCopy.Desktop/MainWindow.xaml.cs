using Microsoft.Win32;
using ReelCopy.Core;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace ReelCopy.Desktop;

public partial class MainWindow : Window
{
    private const string TitleText = "ReelCopy · 拓卡";
    private readonly string state = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"ReelCopy");
    private string Reports => Path.Combine(state,"reports");
    private readonly DispatcherTimer drivesTimer = new(){Interval=TimeSpan.FromSeconds(4)};
    private readonly DispatcherTimer typingTimer = new(){Interval=TimeSpan.FromMilliseconds(150)};
    private readonly List<(string Root,string Title,string Space)> drives = [];
    private readonly Dictionary<Session, CheckBox> sessionChecks = [];
    private readonly Dictionary<string, Tile> byPath = new(StringComparer.OrdinalIgnoreCase);
    private Tile[] shown = [], all = [];
    private ScanResult? library;
    private Session[] groups = [];
    private Session? scope;
    private int gap = 120, columns;
    private string? source, target, second;
    private uint? firstVolume, secondVolume;
    private string? filter;
    private CancellationTokenSource? scanControl;
    private bool ready, scanningDrives, closing;
    private string? lastIssue;
    private int selectedCount;
    private long selectedSize;
    private Visibility ShowIf(bool yes) => yes ? Visibility.Visible : Visibility.Collapsed;
    private static Brush Paint(string key) => (Brush)Application.Current.FindResource(key);
    private T StyleOf<T>(T control, string key) where T:FrameworkElement
    { control.Style = (Style)FindResource(key); return control; }

    internal MainWindow(string stateDirectory) : this() { state=stateDirectory; }

    public MainWindow()
    {
        InitializeComponent();
        var work = SystemParameters.WorkArea;
        Width = Math.Min(Width,work.Width);
        Height = Math.Min(Height,work.Height);
        SizeChanged += (_,e) =>
        {
            SourceColumn.Width = new GridLength(e.NewSize.Width < 1140 ? 204 : 230);
            SetupColumn.Width = new GridLength(e.NewSize.Width < 1140 ? 272 : 302);
        };
        StateChanged += (_,_)=>Shell.Margin = WindowState==WindowState.Maximized ? new Thickness(7) : default;
        drivesTimer.Tick += (_,_)=> RefreshDrives();
        typingTimer.Tick += (_,_)=> { typingTimer.Stop(); UpdateFilter(); };
        Loaded += (_,_) =>
        {
            LoadPreferences();
            ready = true;
            RefreshSources();
            RefreshDrives();
            drivesTimer.Start();
            BuildGroups();
            UpdateFilter();
        };
    }
    private void Minimize(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
    private void Maximize(object sender, RoutedEventArgs e) =>
        WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
    private void ExitApp(object sender, RoutedEventArgs e) => Close();
    private void ClosingWindow(object? sender, CancelEventArgs e)
    {
        if (tasks.Any(t => !t.Finished))
        {
            e.Cancel = true;
            if (closing || MessageBox.Show(this,"仍有任务未结束。要停止拷贝并退出吗？已校验的文件会保留，下次可续拷。",TitleText,
                MessageBoxButton.YesNo,MessageBoxImage.Warning,MessageBoxResult.No) != MessageBoxResult.Yes) return;
            closing = true;
            TransferTab.IsChecked = true;
            foreach (var t in tasks.Where(t => !t.Finished)) t.Control.Cancel();
            return;
        }
        if (ready) SavePreferences();
        drivesTimer.Stop(); typingTimer.Stop();
        scanControl?.Cancel();
    }
    private void KeyPressed(object sender, KeyEventArgs e)
    {
        if (!ready || Keyboard.Modifiers != ModifierKeys.Control) return;
        switch (e.Key)
        {
            case Key.O: ChooseSource(this,e); break;
            case Key.F: ImportTab.IsChecked = true; Search.Focus(); Search.SelectAll(); break;
            case Key.Enter when StartButton.IsEnabled: StartJob(this,e); break;
            case Key.A when Keyboard.FocusedElement is not TextBox && ImportTab.IsChecked == true:
                SelectAllBox.IsChecked = true; ToggleAll(this,e); break;
            default: return;
        }
        e.Handled = true;
    }
    private void PageChanged(object sender,RoutedEventArgs e)
    {
        if (!ready) return;
        ImportPage.Visibility = ShowIf(ImportTab.IsChecked==true);
        JobsPage.Visibility = ShowIf(TransferTab.IsChecked==true);
        HistoryPage.Visibility = ShowIf(HistoryTab.IsChecked==true);
        if (HistoryTab.IsChecked==true) _ = LoadHistory();
        UpdateFooter();
    }

    private void Refresh(object sender,RoutedEventArgs e)
    {
        RefreshDrives();
        if (source != null && scanControl == null) _ = OpenSource(source);
    }
    private async void RefreshDrives()
    {
        if (scanningDrives) return;
        scanningDrives = true;
        try
        {
            var found = await Task.Run(() =>
            {
                List<(string,string,string)> list = [];
                foreach (var disk in DriveInfo.GetDrives())
                {
                    try
                    {
                        if (disk.DriveType is not (DriveType.Removable or DriveType.Fixed) ||
                            Path.GetPathRoot(Environment.SystemDirectory)==disk.Name || !disk.IsReady) continue;
                        if (disk.DriveType != DriveType.Removable && !Directory.Exists(Path.Combine(disk.Name,"DCIM"))) continue;
                        string title = string.IsNullOrWhiteSpace(disk.VolumeLabel) ? "可移动存储" : disk.VolumeLabel;
                        list.Add((disk.Name,$"{title}  ({disk.Name[..2]})",$"可用 {Library.Bytes(disk.AvailableFreeSpace)} / {Library.Bytes(disk.TotalSize)}"));
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                }
                return list;
            });
            if (!drives.SequenceEqual(found))
            {
                drives.Clear(); drives.AddRange(found); RefreshSources();
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { SetNotice(ex.Message,true); }
        finally { scanningDrives = false; }
    }

    private static string FolderName(string path)
    {
        string name = Path.GetFileName(Path.TrimEndingDirectorySeparator(path));
        return string.IsNullOrEmpty(name) ? path : name;
    }
    private void RefreshSources()
    {
        Sources.Children.Clear();
        void Add(string root, string title, string detail, bool removable)
        {
            bool active = string.Equals(root,source,StringComparison.OrdinalIgnoreCase);
            var panel = new StackPanel();
            panel.Children.Add(new TextBlock{ Text=title, FontWeight=FontWeights.SemiBold });
            panel.Children.Add(StyleOf(new TextBlock{ Text=detail, Margin=new(0,4,0,0) },"Meta"));
            var row = new DockPanel();
            row.Children.Add(StyleOf(new TextBlock{ Text=removable?"\uE7F1":"\uE8B7",Margin=new(0,0,10,0),
                Foreground=active ? Paint("Orange") : Paint("Soft") },"Glyph"));
            row.Children.Add(panel);
            var button = new Button{ Content=row, ToolTip=root, Margin=new(0,0,0,6), Padding=new(10,10,7,10),
                HorizontalContentAlignment=HorizontalAlignment.Stretch, Background=active?new SolidColorBrush(Color.FromRgb(57,46,38)):Paint("Canvas"),
                BorderBrush=active?new SolidColorBrush(Color.FromRgb(132,89,53)):Paint("Hair") };
            button.Click += (_,_)=> _ = OpenSource(root);
            Sources.Children.Add(button);
        }
        if (source != null && !drives.Any(d=>d.Root.Equals(source,StringComparison.OrdinalIgnoreCase)))
            Add(source, FolderName(source),source,false);
        foreach(var d in drives) Add(d.Root,d.Title,d.Space,true);
        if (Sources.Children.Count == 0)
        {
            var empty = new StackPanel();
            empty.Children.Add(StyleOf(new TextBlock{ Text="\uE7F1", FontSize=22, Foreground=Paint("Muted") },"Glyph"));
            empty.Children.Add(StyleOf(new TextBlock{ Text="未检测到存储卡",Margin=new(0,8,0,0),HorizontalAlignment=HorizontalAlignment.Center },"Meta"));
            Sources.Children.Add(new Border{ Background=Paint("Canvas"),Padding=new(6,15,6,15),
                CornerRadius=new(8),Child=empty,Margin=new(0,0,0,6) });
        }
    }

    private string? Pick(string title,string? previous=null)
    {
        var picker = new OpenFolderDialog {Title=title, Multiselect=false};
        if (previous != null && Directory.Exists(previous)) picker.InitialDirectory = previous;
        return picker.ShowDialog(this) == true ? picker.FolderName : null;
    }
    private void ChooseSource(object sender, RoutedEventArgs e)
    {
        if (Pick("选择素材来源",source) is { } folder) _ = OpenSource(folder);
    }
    private void DropSource(object sender,DragEventArgs e)
    {
        if (e.Data.GetData(DataFormats.FileDrop) is string[] { Length:1 } paths && Directory.Exists(paths[0]))
            _ = OpenSource(paths[0]);
        else SetNotice("每次请拖入一个来源文件夹",true);
    }
    private void EmptyAction(object sender,RoutedEventArgs e)
    {
        if (scanControl != null) { scanControl.Cancel(); return; }
        if (all.Length == 0) { ChooseSource(sender,e); return; }
        Search.Clear(); scope = null; ((RadioButton)Filters.Children[0]).IsChecked = true;
        BuildGroups(); UpdateFilter();
    }

    internal async Task OpenSource(string folder)
    {
        ImportTab.IsChecked = true;
        scanControl?.Cancel();
        using var request = new CancellationTokenSource();
        scanControl = request;
        source = Paths.DirectoryPath(folder);
        byPath.Clear(); all = []; groups = []; scope = null; library = null; lastIssue = null;
        filter = null; Search.Clear(); ((RadioButton)Filters.Children[0]).IsChecked = true;
        RefreshSources(); BuildGroups(); UpdateFilter();
        var progress = new Progress<int>(count =>
        {
            if (scanControl==request) EmptyDetail.Text = $"已找到 {count:N0} 个文件，正在读取拍摄时间";
        });
        try
        {
            var result = await Task.Run(()=>Library.Scan(folder,request.Token, ((IProgress<int>)progress).Report,WindowsMedia.DateTaken));
            if (scanControl!=request || request.IsCancellationRequested) return;
            library = result;
            all = result.Assets.Select(a=> new Tile(a)).ToArray();
            foreach (var tile in all) byPath[tile.Asset.Path] = tile;
        }
        catch (OperationCanceledException) { if (scanControl==request) lastIssue="扫描已停止"; }
        catch (Exception ex) { if (scanControl==request) lastIssue=ex.Message; }
        finally
        {
            if (scanControl==request)
            {
                scanControl = null;
                Regroup();
            }
        }
    }

    private void SetGap(object sender,RoutedEventArgs e)
    {
        if (!ready) return;
        gap = int.Parse((string)((RadioButton)sender).Tag);
        Regroup();
    }
    private void Regroup()
    {
        groups = Library.Group(library?.Assets ?? [],TimeSpan.FromMinutes(gap));
        scope=null;
        BuildGroups(); UpdateFilter();
    }
    private void BuildGroups()
    {
        sessionChecks.Clear();
        Sessions.Children.Clear();
        GroupCount.Text = groups.Length == 0 ? "" : $"{groups.Length} 场";
        if (groups.Length==0)
        {
            Sessions.Children.Add(StyleOf(new TextBlock {Text="导入后按拍摄时间自动分组",TextWrapping=TextWrapping.Wrap,Margin=new(2,6,2,0)},"Meta"));
            return;
        }
        var every = new Button { Content=$"全部场次     {all.Length:N0}",HorizontalContentAlignment=HorizontalAlignment.Left,
            Background=scope==null ? Paint("Raised") : Brushes.Transparent, Padding=new(11,9,11,9)};
        every.Click += (_,_)=> { scope=null; BuildGroups(); UpdateFilter(); };
        Sessions.Children.Add(every);
        DateTime date = DateTime.MinValue;
        foreach (var session in groups)
        {
            if (date!=session.Day)
            {
                date = session.Day;
                Sessions.Children.Add(StyleOf(new TextBlock {Text=date.ToString("yyyy  /  MM  /  dd"),Margin=new(8,14,0,6)},"Meta"));
            }
            var row = new DockPanel{ Margin=new(7,2,3,2) };
            var select = new CheckBox{ ToolTip="勾选整场" };
            sessionChecks[session]=select;
            select.Click += (_,_)=> { foreach (var a in session.Assets) byPath[a.Path].Selected=select.IsChecked==true; UpdateSelection(); };
            row.Children.Add(select);
            var rename = StyleOf(new Button{Content="\uE70F",FontSize=12,ToolTip="重命名场次",Padding=new(5,8,5,8)},"IconButton");
            rename.Click += (_,_)=>Rename(session);
            DockPanel.SetDock(rename,Dock.Right);
            row.Children.Add(rename);
            var label = new StackPanel();
            label.Children.Add(new TextBlock{Text=$"{session.Name}  ·  {session.Assets.Length}",FontWeight=FontWeights.SemiBold,
                Foreground=scope==session ? Paint("Orange") : Paint("Ink")});
            label.Children.Add(StyleOf(new TextBlock{Text=session.Range,Margin=new(0,3,0,0)},"Meta"));
            var choose = StyleOf(new Button{Content=label,HorizontalContentAlignment=HorizontalAlignment.Stretch,
                ToolTip=$"{session.Name} · {Library.Bytes(session.Size)}",Padding=new(4,6,4,6)},"Ghost");
            choose.Click += (_,_)=>{scope=session; BuildGroups(); UpdateFilter(); };
            row.Children.Add(choose);
            Sessions.Children.Add(new Border {Child=row, CornerRadius=new(7),Background=scope==session ? Paint("Raised"):Brushes.Transparent});
        }
    }
    private void Rename(Session session)
    {
        var dialog = new Window { Title="重命名场次", Owner=this, Width=370, Height=175, ShowInTaskbar=false,
            ResizeMode=ResizeMode.NoResize,WindowStartupLocation=WindowStartupLocation.CenterOwner,
            Background=Paint("Panel"),Foreground=Paint("Ink"),FontFamily=FontFamily,FontSize=14 };
        var form = new StackPanel{ Margin=new(20) };
        var name = new TextBox{ Text=session.Name, MaxLength=80 };
        var save = StyleOf(new Button{Content="保存",HorizontalAlignment=HorizontalAlignment.Right,Margin=new(0,16,0,0),IsDefault=true},"Primary");
        save.Click += (_,_)=>{ if (Paths.Part(name.Text).Length>0) dialog.DialogResult=true; };
        form.Children.Add(name); form.Children.Add(save);
        dialog.Content=form;
        dialog.Loaded += (_,_)=>{name.Focus();name.SelectAll();};
        if (dialog.ShowDialog()==true) { session.Name=Paths.Part(name.Text); BuildGroups(); UpdateFilter(); }
    }
    private void ShowWarnings(object sender,RoutedEventArgs e)
    {
        if (library!=null) MessageBox.Show(this,string.Join("\n",library.Warnings.Take(20))+
            (library.Warnings.Length>20 ? "\n仅显示前 20 条" : ""), "扫描提示",MessageBoxButton.OK,MessageBoxImage.Information);
    }
}
