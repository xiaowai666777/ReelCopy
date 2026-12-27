package app.reelcopy.mobile;

import android.app.Application;
import android.content.*;
import android.net.Uri;
import android.os.*;
import android.provider.DocumentsContract;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;
import static app.reelcopy.mobile.Media.*;

public final class ReelApp extends Application {
    interface Listener { void changed(boolean layout); }
    Listener listener;
    final Handler ui=new Handler(Looper.getMainLooper());
    final ExecutorService worker=Executors.newSingleThreadExecutor();
    final ExecutorService thumbnails=Executors.newFixedThreadPool(2);
    final Settings settings=new Settings();
    Uri source,target;
    List<Item> items=new ArrayList<>();
    List<Group> groups=new ArrayList<>();
    List<String> warnings=new ArrayList<>();
    volatile Control control;
    private Work work;
    boolean scanning,copying;
    String message="", phase="",currentName="", lastReport="";
    int current,total,percent;
    long bytes;
    int copied,skipped,failed;
    private SharedPreferences prefs;

    @Override public void onCreate(){
        super.onCreate();
        prefs=getSharedPreferences("reelcopy",MODE_PRIVATE);
        settings.split=prefs.getBoolean("split",true);
        settings.strict=prefs.getBoolean("strict",false);
        settings.dated=prefs.getBoolean("dated",false);
        settings.layout=prefs.getInt("layout",0);
        settings.gap=prefs.getInt("gap",1);
        settings.project=prefs.getString("project","");
        String targetUri=prefs.getString("target",null);
        if(targetUri!=null) for(UriPermission p:getContentResolver().getPersistedUriPermissions())
            if(p.getUri().toString().equals(targetUri) && p.isWritePermission() && p.isReadPermission())target=p.getUri();
        if(prefs.getBoolean("interrupted",false)) {
            message="上次任务中断，请重新选择来源。已保存的副本会逐一核对。";
            prefs.edit().remove("interrupted").apply();
        }
    }
    void save(){
        prefs.edit().putBoolean("split",settings.split).putBoolean("strict",settings.strict)
            .putBoolean("dated",settings.dated).putInt("layout",settings.layout).putInt("gap",settings.gap)
            .putString("project",settings.project).apply();
    }
    void bind(Listener receiver){ listener=receiver; }
    void notifyUI(boolean layout){ if(listener!=null)listener.changed(layout); }
    boolean busy(){return scanning || copying;}
    int count(){int n=0;for(Item a:items)if(a.selected)n++;return n;}
    String volume(){
        long n=0;boolean unknown=false;
        for(Item a:items)if(a.selected){if(a.size<0)unknown=true;else n+=a.size;}
        return Media.bytes(n)+(unknown?" +":"");
    }
    boolean overlap(Uri a,Uri b) {
        if(a==null||b==null || !Objects.equals(a.getAuthority(),b.getAuthority()))return false;
        if(overlaps(DocumentsContract.getTreeDocumentId(a),DocumentsContract.getTreeDocumentId(b)))return true;
        try{
            return DocumentsContract.isChildDocument(getContentResolver(),Documents.root(a),Documents.root(b))||
                DocumentsContract.isChildDocument(getContentResolver(),Documents.root(b),Documents.root(a));
        }catch(Exception e){return false;}
    }
    void pick(Uri uri,boolean destination,int grant){
        if(busy())return;
        if(overlap(uri,destination?source:target)){
            message="来源和目标需分开，不能相同或互相包含"; lastReport="";notifyUI(true);return;
        }
        message="";
        if(destination){
            Uri previous=target;
            target=uri;
            int flags=grant & (Intent.FLAG_GRANT_READ_URI_PERMISSION|Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            try{
                getContentResolver().takePersistableUriPermission(uri,flags);
                prefs.edit().putString("target",uri.toString()).apply();
            }catch(SecurityException e){
                prefs.edit().remove("target").apply();
                message="本次可用，下次需重新选择保存位置";
            }
            if(previous!=null && !previous.equals(uri)){
                try{getContentResolver().releasePersistableUriPermission(previous,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION|Intent.FLAG_GRANT_WRITE_URI_PERMISSION);}
                catch(SecurityException ignored){}
            }
            notifyUI(true);
        }else{
            source=uri;
            scan();
        }
    }
    void scan(){
        if(busy()||source==null)return;
        items=new ArrayList<>();groups=new ArrayList<>();warnings=new ArrayList<>();
        phase="正在扫描";currentName=Documents.label(source);current=0;total=0;message="";percent=0;bytes=0;
        lastReport="";scanning=true;control=new Control();notifyUI(true);
        worker.execute(()->{
            try{
                Documents docs=new Documents(getContentResolver(),control);
                List<Item> found=docs.scan(source,this::progress);
                List<Group> classified=group(found,settings.gap);
                ui.post(()->{
                    scanning=false; items=found;groups=classified;warnings=docs.warnings;
                    if(items.isEmpty())message="没有找到可导入的素材，请检查目录或文件格式";
                    notifyUI(true);
                });
            }catch(Exception ex){
                ui.post(()->{scanning=false;message=error(ex); notifyUI(true);});
            }
        });
    }
    void progress(String stage,String name,int index,int total,double part,long n){
        ui.post(()->{
            if(!busy())return;
            phase=stage;currentName=name;current=index;this.total=total;bytes=n;
            percent=total==0||work==null?0:work.percent(index,part);notifyUI(false);
        });
    }
    static String error(Throwable ex) {
        if(ex instanceof SecurityException) return "文件夹授权已失效，请重新选择";
        if(ex instanceof Stopped) return "已停止";
        return ex.getMessage()==null?"无法读写，请检查设备与目录权限":ex.getMessage();
    }
    void start(){
        if(busy()||count()==0||target==null||source==null)return;
        if(overlap(source,target)){message="来源和目标目录不能重叠";notifyUI(true);return;}
        save();
        phase="准备拷贝";message="";lastReport="";currentName="正在检查保存位置";
        copied=skipped=failed=percent=0;current=0;bytes=0;total=count();
        work=new Work(items);
        control=new Control();copying=true;
        try { startForegroundService(new Intent(this,CopyService.class)); }
        catch(RuntimeException e){ copying=false;message=error(e); }
        notifyUI(true);
    }
    File reportDir(){return new File(getFilesDir(),"reports");}
    private static String clean(String value){return value.replace('\r',' ').replace('\n',' ').replace('\t',' ');}
    void runCopy(Runnable done){
        worker.execute(()->{
            StringBuilder details=new StringBuilder();
            int good=0,duplicates=0,errors=0,number=0;
            boolean stopped=false,changed=false;
            String summary;
            String reportName=stamp(System.currentTimeMillis(),"yyyyMMdd-HHmmss-SSS")+".txt";
            try{
                prefs.edit().putBoolean("interrupted",true).commit();
                Documents docs=new Documents(getContentResolver(),control);
                for(Item a:items) {
                    if(!a.selected)continue;
                    control.check();
                    number++;
                    try {
                        Documents.Result result=docs.copy(a,target,settings,number,total,this::progress);
                        if(result.skipped)duplicates++;else good++;
                        details.append(result.skipped?"跳过":"完成").append("   ").append(clean(result.path))
                            .append("\nSHA-256  ").append(result.hash).append("\n\n");
                    }catch(Stopped e){throw e;}
                    catch(Exception ex) {
                        errors++;
                        if(error(ex).contains("重新扫描"))changed=true;
                        details.append("失败   ").append(clean(a.name)).append("\n").append(clean(error(ex))).append("\n\n");
                    }
                }
            }catch(Stopped e){stopped=true;}
            catch(Exception ex){errors++;details.append(error(ex));}
            String totals="新拷贝 "+good+"   ·   跳过 "+duplicates+"   ·   失败 "+errors;
            summary=(stopped?"已停止":errors>0?"有文件未完成":"校验完成")+"\n"+totals;
            if(changed)summary+="\n来源信息有变化，请重扫后再拷贝。";
            try {
                if(!reportDir().isDirectory()&&!reportDir().mkdirs())throw new IOException("无法创建记录目录");
                try(Writer writer=new OutputStreamWriter(new FileOutputStream(new File(reportDir(),reportName)),"UTF-8")){
                    writer.write(summary+"\n"+stamp(System.currentTimeMillis(),"yyyy-MM-dd HH:mm:ss")+"\n"+
                        Documents.label(source)+" → "+Documents.label(target)+"\n\n"+details);
                }
            }catch(Exception ex){reportName="";summary+="\n保存记录失败 "+error(ex);}
            prefs.edit().remove("interrupted").commit();
            final int ok=good,dup=duplicates,bad=errors;
            final String msg=summary,report=reportName;
            ui.post(()->{
                copied=ok;skipped=dup;failed=bad;message=msg;lastReport=report;copying=false;
                done.run();notifyUI(true);
            });
        });
    }
}
