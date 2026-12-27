using Microsoft.Win32;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using ReelCopy.Core;

namespace ReelCopy.Desktop;

public partial class MainWindow
{
    private sealed class Row(Job job)
    {
        public Job Job { get; }=job;
        public ReelCopy.Core.Control Control { get; }=new();
        public TextBlock Status { get; }=new(){Text="等待中",FontWeight=FontWeights.SemiBold};
        public TextBlock Detail { get; }=new(){Text="等待前面的任务完成",Margin=new(0,8,0,0),Foreground=Paint("Soft")};
        public TextBlock Numbers { get; }=new(){Text=$"{job.Count} 项  ·  {Library.Bytes(job.Size)}",Foreground=Paint("Soft"),HorizontalAlignment=HorizontalAlignment.Right};
        public ProgressBar Bar { get; }=new(){Maximum=1,Margin=new(0,14,0,3)};
        public StackPanel Actions { get; }=new(){Orientation=Orientation.Horizontal, VerticalAlignment=VerticalAlignment.Center};
        public bool Started, Finished;
        public bool Running => Started && !Finished;
        public bool Conflicts(Job other) =>
            Paths.Overlap(Job.Root,other.Root) || Job.Targets.Any(a=>other.Targets.Any(b=>Paths.Overlap(a,b))) ||
            Job.Targets.Any(a=>Paths.Overlap(a,other.Root)) || other.Targets.Any(b=>Paths.Overlap(b,Job.Root));
    }

    private readonly List<Row> tasks=[];
    private int historyRequest;
    private Button ActionButton(string label, Action action)
    {
        var button=new Button {Content=label, Margin=new(8,0,0,0)};
        button.Click+=(_,_)=>action();
        return button;
    }

    private static Border Card(UIElement element) => new()
    {
        Child=element,Background=Paint("Panel"),BorderBrush=Paint("Hair"),BorderThickness=new(1),
        CornerRadius=new(10), Padding=new(20,17,20,17),Margin=new(0,0,10,13)
    };
    private void StartJob(object sender,RoutedEventArgs e)
    {
        if (ImportTab.IsChecked!=true) { ImportTab.IsChecked=true; return; }
        if (Blocker()!=null || library==null || closing) return;
        Job job=new(library.Root,Targets(),Plan().ToArray(),ReadOptions(),library.SourceVolume,
            second==null ? [firstVolume] : [firstVolume, secondVolume]);
        int hidden = selectedCount-shown.Count(t=>t.Selected);
        if (hidden>0 && MessageBox.Show(this,$"当前筛选以外还有 {hidden} 个已选文件。要拷贝全部 {selectedCount} 个已选文件吗？",TitleText,
            MessageBoxButton.YesNo,MessageBoxImage.Question,MessageBoxResult.No)!=MessageBoxResult.Yes) return;
        Enqueue(job);
    }

    internal void Enqueue(Job job)
    {
        var row=new Row(job);
        tasks.Add(row);
        var content=new StackPanel();
        var header=new DockPanel();
        var pause=new Button {Content="暂停", Margin=new(8,0,0,0)};
        pause.IsEnabled=false;
        pause.Click+=(_,_)=>
        {
            if (row.Finished || row.Control.Cancelled) return;
            if (row.Control.Paused)
            {
                row.Control.Resume(); pause.Content="暂停"; row.Status.Text="继续拷贝";
            }
            else { row.Control.Pause(); pause.Content="继续"; row.Status.Text="已暂停"; }
        };
        row.Actions.Children.Add(pause);
        var stop=ActionButton("停止",()=>
        {
            if (row.Finished || row.Control.Cancelled) return;
            row.Control.Cancel(); row.Status.Text="正在停止"; row.Actions.IsEnabled=false;
            if (!row.Started)
            {
                row.Started=row.Finished=true;
                row.Status.Text="已取消"; row.Detail.Text="任务尚未写入文件";
                row.Actions.Children.Clear(); row.Control.Dispose(); UpdateFooter();
            }
        });
        row.Actions.Children.Add(stop);
        DockPanel.SetDock(row.Actions,Dock.Right);
        header.Children.Add(row.Actions);
        var info=new StackPanel { Margin=new(0,0,10,0) };
        var title=StyleOf(new TextBlock { Text=$"{FolderName(job.Root)}   →   {string.Join("   +   ",job.Targets.Select(FolderName))}" },"H");
        info.Children.Add(title);
        string paths=$"{job.Root}   →   {string.Join("   +   ",job.Targets)}";
        info.Children.Add(StyleOf(new TextBlock{ Text=paths, ToolTip=paths, Margin=new(0,5,0,0) },"Meta"));
        header.Children.Add(info); content.Children.Add(header);
        content.Children.Add(row.Bar);
        var details=new DockPanel{Margin=new(0,10,0,0)};
        DockPanel.SetDock(row.Numbers,Dock.Right);
        details.Children.Add(row.Numbers); details.Children.Add(row.Status);
        content.Children.Add(details); content.Children.Add(row.Detail);
        NoJobs.Visibility=Visibility.Collapsed;
        JobList.Children.Insert(0,Card(content));
        TransferTab.IsChecked=true;
        Dispatch();
    }

    private void Dispatch()
    {
        if (closing)
        {
            foreach (var row in tasks.Where(t=>!t.Started)) { row.Started=row.Finished=true; row.Control.Dispose(); }
            if (!tasks.Any(t=>t.Running)) Dispatcher.InvokeAsync(Close);
            return;
        }
        while (tasks.Count(t=>t.Running)<2)
        {
            var next=tasks.FirstOrDefault(t=>!t.Started && !tasks.Any(a=>a.Running && a.Conflicts(t.Job)));
            if (next==null) break;
            next.Started=true; _ = Execute(next);
        }
        UpdateFooter();
    }

    private async Task Execute(Row row)
    {
        row.Status.Text="正在检查目录";
        row.Actions.Children[0].IsEnabled=true;
        row.Detail.Text="检查目标文件夹与剩余空间";
        var update=new Progress<Update>(u=>
        {
            if (row.Finished || row.Control.Paused || row.Control.Cancelled) return;
            row.Bar.Value=u.Fraction;
            row.Status.Text=$"{u.Phase}  ·  {u.File}";
            row.Numbers.Text=$"{u.Fraction:P0}     {u.Index} / {u.Count}";
            var remain = u.Speed > 0 && u.Phase=="拷贝中" ?
                $"   ·   剩余写入约 {TimeSpan.FromSeconds(Math.Min(864000, Math.Max(0,u.Total-u.Done)/u.Speed)):g}" : "";
            row.Detail.Text=$"{u.Target}   ·   {Library.Bytes((long)u.Speed)}/s   ·   共 {Library.Bytes(u.Total)}{remain}";
        });
        try
        {
            var engine=new Transfer(state);
            var report=await Task.Run(()=>engine.Run(row.Job,row.Control,((IProgress<Update>)update).Report));
            row.Status.Text=report.Cancelled?"已停止":report.Complete?"已完成校验":"部分文件未能拷贝";
            if (report.Complete) row.Bar.Value=1;
            row.Bar.Foreground=row.Status.Foreground=Paint(report.Complete?"Green":report.Cancelled?"Orange":"Warn");
            row.Numbers.Text=report.Summary;
            var error=report.Files.FirstOrDefault(x=>x.Outcome==Outcome.Failed);
            row.Detail.Text=error!=null ? $"{Path.GetFileName(error.Source)}  ·  {error.Message}" :
                report.Cancelled ? "已验证的文件保留。再次执行相同任务会检查断点。" :
                $"SHA-256 一致   ·   用时 {(report.Finished-report.Started).TotalSeconds:0.0} 秒";
            row.Detail.ToolTip=row.Detail.Text;
            row.Actions.Children.Clear(); row.Actions.IsEnabled=true;
            if (!report.Complete) row.Actions.Children.Add(ActionButton("重试",()=>Enqueue(row.Job with { Options=row.Job.Options with { Dedup=true } })));
            if (report.Files.Count>0) row.Actions.Children.Add(ActionButton("查看详情",()=>ShowDetails(report)));
            row.Actions.Children.Add(ActionButton("打开目标",()=>Reveal(row.Job.Targets[0])));
            try
            {
                await Task.Run(()=>History.Save(report,Reports));
                if (HistoryTab.IsChecked==true) _=LoadHistory();
            }
            catch (Exception e) { row.Detail.Text+=$"   ·   记录保存失败 {e.Message}"; }
        }
        catch (Exception e)
        {
            row.Status.Text="无法启动任务"; row.Status.Foreground=Paint("Warn"); row.Detail.Text=e.Message;
            row.Detail.ToolTip=e.ToString();
            row.Actions.Children.Clear(); row.Actions.IsEnabled=true;
            row.Actions.Children.Add(ActionButton("重新设置",()=>ImportTab.IsChecked=true));
        }
        finally
        {
            row.Finished=true; row.Control.Dispose(); Dispatch();
        }
    }
    private void OpenReports(object sender,RoutedEventArgs e)
    {
        try { Directory.CreateDirectory(Reports); Reveal(Reports); }
        catch (Exception ex) {SetNotice(ex.Message,true);}
    }
    private void Reveal(string path,bool select=false)
    {
        try
        {
            if (!File.Exists(path) && !Directory.Exists(path)) throw new FileNotFoundException($"文件或目录不存在，请检查磁盘 {path}");
            Process.Start(select ? new ProcessStartInfo("explorer.exe",$"/select,\"{path}\"") { UseShellExecute=true }
                : new ProcessStartInfo(path){ UseShellExecute=true });
        }
        catch (Exception ex) { MessageBox.Show(this,ex.Message,TitleText,MessageBoxButton.OK,MessageBoxImage.Warning); }
    }
    private async Task LoadHistory()
    {
        int request=++historyRequest;
        HistoryList.Children.Clear();
        var loading=new TextBlock { Text="正在加载记录…", Foreground=Paint("Soft") };
        HistoryList.Children.Add(loading);
        try
        {
            var paths=await Task.Run(() => Directory.Exists(Reports)
                ? Directory.EnumerateFiles(Reports,"*.json").OrderDescending().Take(100).ToArray() : []);
            if (request!=historyRequest) return;
            int failures=0;
            foreach (var path in paths)
            {
                Report? report;
                try { report=await Task.Run(()=>History.Load(path)); }
                catch (Exception) { failures++; continue; }
                if (request!=historyRequest) return;
                if (report?.Files==null || report.Targets is not {Length:>0}) {failures++; continue;}
                var row=new DockPanel();
                var actions=new StackPanel { Orientation=Orientation.Horizontal, VerticalAlignment=VerticalAlignment.Center };
                DockPanel.SetDock(actions,Dock.Right);
                actions.Children.Add(ActionButton("详情", async ()=>
                {
                    try { if (await Task.Run(()=>History.Load(path)) is {} log) ShowDetails(log); }
                    catch (Exception ex) { SetNotice(ex.Message,true); }
                }));
                actions.Children.Add(ActionButton("导出",()=>Export(path)));
                row.Children.Add(actions);
                var text=new StackPanel();
                text.Children.Add(StyleOf(new TextBlock { Text=$"{report.Started.LocalDateTime:yyyy-MM-dd  HH:mm}     {FolderName(report.Source)}    →    {string.Join(" + ",report.Targets.Select(FolderName))}" },"H"));
                text.Children.Add(new TextBlock { Text=$"{(report.Complete ? "校验通过" : report.Cancelled ? "已停止" : "有异常")}     {report.Summary}", Margin=new(0,6,0,0),
                    Foreground=Paint(report.Complete?"Green":"Orange") });
                row.Children.Add(text);
                HistoryList.Children.Add(Card(row));
            }
            if (request!=historyRequest) return;
            if (failures>0) loading.Text=$"有 {failures} 条记录无法读取";
            else if (paths.Length==0) loading.Text="暂无拷贝记录";
            else HistoryList.Children.Remove(loading);
        }
        catch (Exception ex) { loading.Text=ex.Message; }
    }
    private void Export(string path)
    {
        var dialog=new SaveFileDialog { Title="导出校验记录", FileName=Path.GetFileName(path), Filter="JSON 文件|*.json" };
        if (dialog.ShowDialog(this)!=true) return;
        try { File.Copy(path,dialog.FileName,true); SetNotice("已导出记录"); }
        catch (Exception e) { SetNotice(e.Message,true); }
    }
    private void ShowDetails(Report report)
    {
        var dialog = new Window { Title="文件校验明细", Owner=this, Width=Math.Min(920,ActualWidth-60), Height=Math.Min(620,ActualHeight-64),
            WindowStartupLocation=WindowStartupLocation.CenterOwner,Background=Paint("Panel"),Foreground=Paint("Ink"),
            FontFamily=FontFamily,FontSize=14,ShowInTaskbar=false };
        var dock=new DockPanel {Margin=new(20)};
        var summary=StyleOf(new TextBlock { Text=report.Summary,Margin=new(0,0,0,14) },"H");
        DockPanel.SetDock(summary,Dock.Top);
        dock.Children.Add(summary);
        var details=new TextBox { IsReadOnly=true, TextWrapping=TextWrapping.Wrap,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled, VerticalContentAlignment=VerticalAlignment.Top };
        details.Text=string.Join("\n\n",report.Files.OrderByDescending(r=>r.Outcome==Outcome.Failed).Select(r=>
        {
            string state=r.Outcome switch { Outcome.Copied=>"校验通过",Outcome.Skipped=>"跳过",Outcome.Stopped=>"停止",_=>"失败" };
            return $"{state}   ·   {Library.Bytes(r.Bytes)}{(r.Resumed>0?$"   ·   已续拷 {Library.Bytes(r.Resumed)}":"")}\n{r.Source}\n→ {r.Destination}"+
                (r.Sha256==null?"":$"\nSHA-256   {r.Sha256}")+(r.Message==null?"":"\n"+r.Message);
        }));
        dock.Children.Add(details); dialog.Content=dock; dialog.ShowDialog();
    }
}
