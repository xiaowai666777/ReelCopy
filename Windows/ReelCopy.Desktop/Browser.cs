using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using ReelCopy.Core;

namespace ReelCopy.Desktop;

public partial class MainWindow
{
    private void FilterChanged(object sender,RoutedEventArgs e)
    {
        if (!ready) return;
        if (sender is RadioButton element) filter = element.Tag as string;
        if (sender is TextBox) { typingTimer.Stop(); typingTimer.Start(); }
        else UpdateFilter();
    }
    private void UpdateFilter()
    {
        string text = Search.Text.Trim();
        var candidates = scope == null ? all : scope.Assets.Select(a=>byPath[a.Path]);
        shown = [.. candidates.Where(t=>(filter==null || filter=="All" || t.Asset.Kind.ToString()==filter)
            && t.Name.Contains(text,StringComparison.OrdinalIgnoreCase))];
        LibraryTitle.Text = scope == null ? "素材库" : $"{scope.Day:MM.dd}  /  {scope.Name}";
        LibrarySub.Text = all.Length == 0 ? "照片、RAW、视频与附属文件" :
            $"{shown.Length:N0} 个文件   ·   {Library.Bytes(shown.Sum(t=>t.Asset.Size))}";
        LibraryTitle.ToolTip=source;
        Empty.Visibility=ShowIf(shown.Length==0);
        MediaRows.Visibility=ShowIf(shown.Length>0);
        SelectBar.Visibility=ShowIf(shown.Length>0);
        int warnings=library?.Warnings.Length ?? 0;
        WarningsButton.Visibility=ShowIf(warnings>0);
        WarningsButton.Content=$"{warnings} 条扫描提示";
        EmptyArtwork.Visibility=ShowIf(all.Length==0);
        if (scanControl!=null)
        {
            EmptyTitle.Text="正在扫描素材"; EmptyDetail.Text="读取拍摄时间和文件信息"; EmptyButton.Content="停止扫描";
        }
        else if (all.Length>0)
        {
            EmptyTitle.Text="没有符合条件的素材"; EmptyDetail.Text="试试其他场次、格式或文件名"; EmptyButton.Content="清除筛选";
        }
        else
        {
            EmptyTitle.Text=lastIssue!=null ? "扫描未完成" : source==null ? "选择要导入的素材" : "没有可导入的素材";
            EmptyDetail.Text=lastIssue ?? (source==null ? "连接存储卡，或将来源文件夹拖到这里" : "请检查文件夹、访问权限和文件格式");
            EmptyDetail.MaxWidth=Math.Max(280,MediaRows.ActualWidth-60);
            EmptyDetail.ToolTip=lastIssue;
            EmptyButton.Content="选择来源文件夹";
        }
        FillRows(true);
        UpdateSelection();
    }
    private void SwitchMode(object sender,RoutedEventArgs e) { if (ready) FillRows(true); }
    private void RowsResized(object sender,SizeChangedEventArgs e) { if (ready && e.WidthChanged) FillRows(false); }

    private void FillRows(bool force)
    {
        bool grid = GridMode.IsChecked==true;
        int count = grid ? Math.Max(1,(int)((MediaRows.ActualWidth - 12) / 164)) : 1;
        if (columns==count && !force) return;
        columns=count;
        // Virtualize complete rows so recycling remains efficient for large cards.
        var layout = new FrameworkElementFactory(typeof(UniformGrid));
        layout.SetValue(UniformGrid.ColumnsProperty,columns);
        var strip = new FrameworkElementFactory(typeof(ItemsControl));
        strip.SetValue(ItemsControl.ItemsPanelProperty, new ItemsPanelTemplate(layout));
        strip.SetValue(ItemsControl.ItemTemplateProperty,FindResource(grid?"Thumb":"ListItem"));
        strip.SetBinding(ItemsControl.ItemsSourceProperty,new System.Windows.Data.Binding());
        MediaRows.ItemTemplate = new DataTemplate {VisualTree=strip};
        MediaRows.ItemsSource = shown.Chunk(columns).ToArray();
        if (force && MediaRows.Items.Count!=0) MediaRows.ScrollIntoView(MediaRows.Items[0]);
    }

    private void ThumbnailLoaded(object sender,RoutedEventArgs e) => LoadThumbnail((Image)sender);
    private void ThumbnailChanged(object sender, DependencyPropertyChangedEventArgs e)
    { if (sender is Image { IsLoaded:true } image) LoadThumbnail(image); }
    private static void LoadThumbnail(Image image)
    {
        if (image.DataContext is Tile tile) _ = tile.LoadAsync(()=> image.IsLoaded && image.DataContext == tile);
    }
    private void SelectAsset(object sender, RoutedEventArgs e)
    {
        if (((Button)sender).DataContext is not Tile t) return;
        t.Selected = !t.Selected; UpdateSelection();
    }
    private void OpenFile(object sender,MouseButtonEventArgs e)
    {
        if (((Button)sender).DataContext is Tile t) Reveal(t.Asset.Path, t.Asset.Kind==Kind.Sidecar);
        e.Handled=true;
    }
    private void ToggleAll(object sender,RoutedEventArgs e)
    {
        foreach (var t in shown) t.Selected = SelectAllBox.IsChecked==true;
        UpdateSelection();
    }
    private static bool? Mark(int n,int total) => n==0 ? false : n==total ? true : null;

    private void UpdateSelection()
    {
        SelectAllBox.IsChecked=Mark(shown.Count(t=>t.Selected),shown.Length);
        selectedCount=0; selectedSize=0;
        foreach (var t in all.Where(t=>t.Selected)) { selectedCount++; selectedSize+=t.Asset.Size; }
        foreach (var (group,check) in sessionChecks)
            check.IsChecked=Mark(group.Assets.Count(a=>byPath[a.Path].Selected),group.Assets.Length);
        UpdatePreview();
        UpdateFooter();
    }
    private Options ReadOptions() => new(Project.Text.Trim(),
        BySession.IsChecked==true ? Layout.Sessions : ByOriginal.IsChecked==true ? Layout.Original : Layout.Flat,
        SplitFormat.IsChecked==true,Dedup.IsChecked==true,Strict.IsChecked==true,PrefixDate:PrefixDate.IsChecked==true);

    private IEnumerable<PlannedItem> Plan()
    {
        if (library==null) return [];
        var selection = all.Where(t=>t.Selected).Select(t=>t.Asset.Path).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return Library.Plan(library.Root,groups,selection,ReadOptions());
    }

    private void OptionsChanged(object sender,RoutedEventArgs e)
    {
        if (!ready) return;
        UpdatePreview(); UpdateFooter();
    }
    private void UpdatePreview()
    {
        var first=Plan().FirstOrDefault();
        var opt=ReadOptions();
        string sample = first?.Relative ?? Path.Combine(Paths.Part(opt.Project), opt.Layout switch
        {
            Layout.Sessions=>"拍摄日期\\场次 01", Layout.Original=>"DCIM", _=>""
        }, opt.SplitFormat ? "MOV" : "",opt.PrefixDate?"拍摄时间_文件名.MOV":"文件名.MOV");
        Preview.Text=sample.Replace("\\"," / ");
        Preview.ToolTip=target==null ? sample : Path.Combine(target,sample);
    }

    private void SetNotice(string text,bool error=false)
    {
        Notice.Text=text;
        Notice.ToolTip=text;
        Notice.Foreground=Paint(error?"Warn":"Soft");
    }

    private string[] Targets() => new[] {target,second}.OfType<string>().ToArray();
    private string? Blocker()
    {
        if (scanControl!=null) return "扫描完成后可开始拷贝";
        if (source==null) return "等待选择来源";
        if (selectedCount==0) return "请勾选要拷贝的素材";
        if (target==null) return "请选择目标文件夹";
        if (Targets().Any(d=>Paths.Overlap(source,d))) return "来源和目标不能相同或相互包含";
        if (second!=null && Paths.Overlap(target,second)) return "两个目标不能相同或相互包含";
        return null;
    }

    private void UpdateFooter()
    {
        if (!ready) return;
        TransferTab.Content=tasks.Any(t=>!t.Finished) ? $"传输任务  {tasks.Count(t=>!t.Finished)}" : "传输任务";
        if (ImportTab.IsChecked!=true)
        {
            int active=tasks.Count(t=>t.Running);
            StartText.Text="继续导入"; StartButton.IsEnabled=!closing;
            SelectionText.Text=$"进行中 {active}   ·   等待 {tasks.Count(t=>!t.Started)}";
            SelectionSub.Text=$"本次已结束 {tasks.Count(t=>t.Finished)} 个任务";
            SetNotice("拷贝记录只保存在本机");
            return;
        }
        int hidden = selectedCount - shown.Count(t=>t.Selected);
        SelectionText.Text=$"已选 {selectedCount:N0} 个文件    ·    {Library.Bytes(selectedSize)}";
        SelectionSub.Text=hidden>0 ? $"含筛选范围外的 {hidden:N0} 个已选文件" :
            second==null ? "只读取来源文件" : $"双目标写入约 {Library.Bytes(selectedSize*2)}";
        string? block=Blocker();
        StartButton.IsEnabled=block==null && !closing;
        StartText.Text="开始拷贝";
        StartButton.ToolTip=block ?? "开始拷贝并校验  Ctrl+Enter";
        string summary=second!=null && Path.GetPathRoot(target)==Path.GetPathRoot(second)
            ? "两个目标位于同一盘符，建议换盘备份" : $"拷贝到 {Targets().Length} 个位置";
        SetNotice(block ?? summary, block!=null && target!=null && selectedCount!=0);
    }

    private void TargetClick(object sender,RoutedEventArgs e)
    {
        bool extra = (string)((Button)sender).Tag=="1";
        string? path=Pick(extra?"选择第二份备份的位置":"选择目标文件夹",extra ? second : target);
        if (path!=null) SetDestination(path,extra);
    }
    internal void SetDestination(string path,bool extra)
    {
        path=Paths.DirectoryPath(path);
        if (extra)
        {
            secondVolume=Paths.Volume(path);
            second=path; SecondLabel.Text=FolderName(path); Second.ToolTip=path; RemoveSecond.Visibility=Visibility.Visible;
        }
        else
        {
            firstVolume=Paths.Volume(path);
            target=path; DestinationName.Text=FolderName(path); ChooseDestination.ToolTip=path;
            DestinationSpace.Text=path;
            try
            {
                if (Path.GetPathRoot(path) is {Length:3} root)
                    DestinationSpace.Text=$"{root[..2]}   ·   可用 {Library.Bytes(new DriveInfo(path).AvailableFreeSpace)}";
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        UpdatePreview(); UpdateFooter();
    }
    private void ClearSecond(object sender,RoutedEventArgs e)
    {
        secondVolume=null;
        second=null; SecondLabel.Text="添加第二份备份"; Second.ToolTip=null;
        RemoveSecond.Visibility=Visibility.Collapsed;
        UpdateFooter();
    }
}
