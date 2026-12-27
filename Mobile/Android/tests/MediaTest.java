package app.reelcopy.mobile;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import static app.reelcopy.mobile.Media.*;

public final class MediaTest {
    static int n;
    static void check(boolean value,String label) {
        if(!value)throw new AssertionError(label);
        System.out.println("ok "+(++n)+" "+label);
    }
    static Item file(String dir,String name,long size,long time) {
        return new Item(dir+"/"+name,name,dir,size,time,time);
    }
    static Digest read(byte[] data,long size,Control c) throws IOException {
        return transfer(new ByteArrayInputStream(data),null,size,new byte[2],c,null);
    }
    public static void main(String[] args) throws Exception {
        TimeZone.setDefault(TimeZone.getTimeZone("UTC"));
        check(kind("C001.MOV")==VIDEO && kind("01.cr3")==RAW && kind("clip.XMP")==SIDE && kind("note.txt")==-1,"formats");
        check(safe("../take:1/").equals("_take_1_") && safe("..").isEmpty(),"safe segments");
        check(numbered("a.2.mov",2).equals("a.2_2.mov")&&numbered("file",3).equals("file_3"),"numbering");
        check(overlaps("primary:DCIM","PRIMARY:dcim/F")&&!overlaps("primary:A","primary:AB"),"containment");
        check(overlaps("ABCD-0001:","abcd-0001:Folder")&&!overlaps("A:data","B:data"),"volume roots");
        long midnight=1704067200000L;
        Item raw=file("card","Shot.CR3",5,midnight);
        Item edits=file("card","shot.CR3.XMP",5,midnight+86400000L);
        Item movie=file("card","clip.mp4",500,midnight+7200000);
        Item other=file("card2","shot.xmp",3,midnight+86400000L);
        List<Item> items=new ArrayList<>(Arrays.asList(edits,other,movie,raw));
        alignSidecars(items);
        check(edits.time==raw.time&&other.time!=raw.time,"same-folder pairing");
        List<Group> groups=group(items,1);
        check(groups.size()==3 && groups.get(0).items.size()==2,"two-hour boundary and midnight");
        check(groups.get(0).title.equals(groups.get(2).title),"day restarts session numbering");
        check(group(items,2).size()==2,"daily grouping");
        Settings settings=new Settings();settings.project="Test/01";settings.layout=1;
        check(settings.folder(movie).equals("Test_01/card/MP4/"),"original directories and format");
        settings.layout=2;settings.split=false;settings.dated=true;
        check(settings.folder(movie).equals("Test_01/") && settings.name(movie).equals("20240101_020000_clip.mp4"),"flat and dated layout");
        check(new Work(items).percent(3,0)==1,"byte-weighted progress");
        Item huge=file("card","4gb.mov",4294967433L,midnight);
        check(new Work(Arrays.asList(raw,huge)).percent(2,.50)==50 && bytes(huge.size).startsWith("4.0"),"64-bit length");
        check(new Work(Arrays.asList(raw,file("d","file.raw",-1,1))).percent(2,0)==50,"unknown size fallback");
        byte[] ascii="abc".getBytes(StandardCharsets.US_ASCII);
        ByteArrayOutputStream out=new ByteArrayOutputStream();
        Digest d=transfer(new ByteArrayInputStream(ascii),out,3,new byte[2],new Control(),null);
        check(d.hash.equals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")&&Arrays.equals(out.toByteArray(),ascii),"known digest and streamed copy");
        check(d.matches(read(ascii,-1,new Control()))&&!d.matches(read(new byte[]{0,1,2},3,new Control())),"same length different data");
        for(long size:new long[]{2,4}) {
            try {read(ascii,size,new Control());throw new AssertionError("size");}
            catch(IOException e){check(true,"unexpected size "+size);}
        }
        try {read(new byte[0],-1,new Control());throw new AssertionError("empty");}
        catch(IOException e){check(true,"empty source");}
        Control interrupted=new Control();
        try {transfer(new ByteArrayInputStream(ascii),null,3,new byte[1],interrupted,i->interrupted.stop());
             throw new AssertionError("ignored cancel");}
        catch(Stopped e){check(true,"cancel during transfer");}
        Control paused=new Control();paused.pause(true);
        ExecutorService thread=Executors.newSingleThreadExecutor();
        try {
            CountDownLatch started=new CountDownLatch(1);
            Future<Digest> pending=thread.submit(()->{ started.countDown();return read(ascii,3,paused); });
            started.await(2,TimeUnit.SECONDS);
            check(!pending.isDone(),"pause");
            paused.pause(false);
            check(d.matches(pending.get(2,TimeUnit.SECONDS)),"resume");
        } finally { paused.stop();thread.shutdownNow(); }
        System.out.println("Passed "+n+" Java checks");
    }
}
