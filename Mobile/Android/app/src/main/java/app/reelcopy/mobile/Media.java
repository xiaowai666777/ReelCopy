package app.reelcopy.mobile;

import java.io.*;
import java.security.*;
import java.text.SimpleDateFormat;
import java.util.*;

final class Media {
    static final int PHOTO=0, RAW=1, VIDEO=2, SIDE=3;
    static final String[] KINDS={"照片","RAW","视频","附属"};
    static final String[] LAYOUTS={"按场次","原目录","平铺"};
    static final String[] GAPS={"30 分钟","2 小时","按天"};
    static final int[] MINUTES={30,120,1440};
    private static final Map<String,Integer> FORMATS = new HashMap<>();
    static {
        add(PHOTO,"jpg jpeg heic heif png tif tiff webp bmp gif avif jxl hif");
        add(RAW,"arw cr3 cr2 dng nef raf orf rw2 pef srw sr2 3fr erf kdc mrw nrw x3f rwl iiq mos dcr crw raw");
        add(VIDEO,"mp4 mov mxf avi mts m2ts m4v mpg mpeg mkv webm wmv braw r3d insv lrv m2t ts");
        add(SIDE,"xmp srt thm aae dop xml wav bmn");
    }
    private static void add(int kind,String formats) { for(String f:formats.split(" ")) FORMATS.put(f,kind); }
    static String ext(String name) {
        int i=name.lastIndexOf('.');
        return i<=0?"":name.substring(i+1).toLowerCase(Locale.ROOT);
    }
    static int kind(String name) { return FORMATS.getOrDefault(ext(name),-1); }
    static String safe(String name) {
        String s=name.replaceAll("[\\\\/:*?\"<>|\\p{Cntrl}]","_").trim().replaceAll("^[. ]+|[. ]+$","");
        if (s.codePointCount(0,s.length())>64) s=s.substring(0,s.offsetByCodePoints(0,64));
        return s;
    }
    static String numbered(String name,int index) {
        if(index<=1) return name;
        int i=name.lastIndexOf('.');
        return i<=0 ? name+"_"+index : name.substring(0,i)+"_"+index+name.substring(i);
    }
    static String bytes(long bytes) {
        if(bytes<0) return "大小未知";
        String[] names={"B","KB","MB","GB","TB","PB","EB"};
        int i=0; double n=bytes;
        while(n>=1024 && i<names.length-1) { i++; n/=1024; }
        return String.format(Locale.US,i==0?"%.0f %s":"%.1f %s",n,names[i]);
    }
    static String stamp(long time,String format) {
        return new SimpleDateFormat(format,Locale.CHINA).format(new Date(time));
    }
    static final class Item {
        final String uri, name, original;
        final long size, modified;
        long time;
        final int kind;
        boolean selected=true;
        String session="";
        Item(String uri,String name,String original,long size,long modified,long time) {
            this.uri=uri; this.name=name; this.original=original; this.size=size;
            this.modified=modified; this.time=time; this.kind=kind(name);
        }
    }
    static final class Group {
        String title, day;
        final List<Item> items=new ArrayList<>();
        Group(String day, String title) { this.day=day; this.title=title; }
        int count() { int c=0; for(Item a:items) if(a.selected) c++; return c; }
        String timeRange() {
            return stamp(items.get(0).time,"HH:mm")+" – "+stamp(items.get(items.size()-1).time,"HH:mm");
        }
    }
    static final class Settings {
        String project="";
        int gap=1, layout=0;
        boolean split=true, strict=false, dated=false;
        String folder(Item a) {
            StringBuilder b=new StringBuilder();
            String prefix=safe(project);
            if(!prefix.isEmpty()) b.append(prefix).append('/');
            if(layout==0) b.append(a.session).append('/');
            if(layout==1 && !a.original.isEmpty()) b.append(a.original).append('/');
            if(split) b.append(ext(a.name).toUpperCase(Locale.ROOT)).append('/');
            return b.toString();
        }
        String name(Item a) { return (dated?stamp(a.time,"yyyyMMdd_HHmmss")+"_":"")+a.name; }
    }
    static void alignSidecars(List<Item> items) {
        Map<String,Item> sources=new HashMap<>();
        for(Item a:items)if(a.kind!=SIDE){
            String k=(a.original+"/"+a.name.substring(0,a.name.lastIndexOf('.'))).toLowerCase(Locale.ROOT);
            Item old=sources.get(k);
            if(old==null || old.kind<a.kind)sources.put(k,a);
        }
        for(Item a:items)if(a.kind==SIDE && !"wav".equals(ext(a.name))) {
            String base=a.name.substring(0,a.name.lastIndexOf('.'));
            String k=(a.original+"/"+base).toLowerCase(Locale.ROOT);
            Item paired=sources.get(k);
            if(paired==null && kind(base)>=0)paired=sources.get(k.substring(0,k.lastIndexOf('.')));
            if(paired!=null)a.time=paired.time;
        }
    }

    static List<Group> group(List<Item> items,int gap) {
        items.sort(Comparator.comparingLong((Item a)->a.time).thenComparing(a->a.name).thenComparing(a->a.uri));
        List<Group> result=new ArrayList<>();
        int n=0;
        long last=0;
        Group current=null;
        SimpleDateFormat format = new SimpleDateFormat("yyyy-MM-dd",Locale.CHINA);
        for(Item a:items) {
            String day=a.time>0?format.format(new Date(a.time)):"时间未知";
            boolean newDay=current==null || !current.day.equals(day);
            if(newDay || a.time-last>=MINUTES[gap]*60000L) {
                if(newDay) n=0;
                current=new Group(day,String.format(Locale.CHINA,"场次 %02d",++n));
                result.add(current);
            }
            current.items.add(a);
            a.session=current.day+"/"+current.title;
            last=a.time;
        }
        return result;
    }

    // Use the planned byte count for mixed photo/video jobs. If a provider has no sizes, use item count.
    static final class Work {
        final long total;
        private final long[] prefix;
        Work(List<Item> items) {
            int selected=0;
            for(Item a:items) if(a.selected)selected++;
            prefix=new long[selected+1];
            boolean reliable=true;
            int i=0;
            for(Item a:items)if(a.selected){
                if(a.size<=0 || a.size>Long.MAX_VALUE-prefix[i])reliable=false;
                prefix[i+1]=reliable?prefix[i]+a.size:0;
                i++;
            }
            if(!reliable)for(int p=0;p<prefix.length;p++)prefix[p]=p;
            total=prefix[selected];
        }
        int percent(int index,double part) {
            if(total==0 || index<1 || index>=prefix.length)return 0;
            double done=prefix[index-1]+(prefix[index]-prefix[index-1])*Math.max(0,Math.min(1,part));
            return (int)Math.min(99,100*done/total);
        }
    }

    static final class Stopped extends InterruptedIOException { Stopped(){super("已停止");} }
    static final class Control {
        volatile boolean cancelled, paused;
        synchronized void stop() { cancelled=true; paused=false; notifyAll(); }
        synchronized void pause(boolean value) { paused=value; notifyAll(); }
        synchronized void check() throws Stopped {
            while(paused && !cancelled) {
                try {wait();} catch (InterruptedException e){Thread.currentThread().interrupt();throw new Stopped();}
            }
            if(cancelled) throw new Stopped();
        }
    }
    interface Counter { void accept(long bytes); }
    static final class Digest {
        final String hash; final long length;
        Digest(String h,long n){hash=h;length=n;}
        boolean matches(Digest other) {return other!=null && length==other.length && hash.equals(other.hash);}
    }
    static Digest transfer(InputStream in,OutputStream out,long size,byte[] buffer,Control ctl,Counter progress) throws IOException {
        MessageDigest digest;
        try {digest=MessageDigest.getInstance("SHA-256");} catch(NoSuchAlgorithmException e){throw new IOException(e);}
        long bytes=0;
        while(true) {
            ctl.check();
            int n=in.read(buffer);
            if(n<0)break;
            if(n==0)continue;
            if(out!=null)out.write(buffer,0,n);
            digest.update(buffer,0,n);
            bytes+=n;
            if(progress!=null)progress.accept(bytes);
        }
        ctl.check();
        if(bytes==0 || (size>=0 && bytes!=size)) throw new IOException("文件长度不一致，未保存副本");
        if(out!=null)out.flush();
        StringBuilder hex=new StringBuilder(64);
        for(byte b:digest.digest()) hex.append(Character.forDigit((b>>4)&15,16)).append(Character.forDigit(b&15,16));
        return new Digest(hex.toString(),bytes);
    }
    static boolean overlaps(String a,String b) {
        a=a.replaceAll("/+$","").toLowerCase(Locale.ROOT);
        b=b.replaceAll("/+$","").toLowerCase(Locale.ROOT);
        return a.equals(b)||a.startsWith(b+"/")||b.startsWith(a+"/")||
            (a.endsWith(":") && b.startsWith(a)) || (b.endsWith(":") && a.startsWith(b));
    }
}
