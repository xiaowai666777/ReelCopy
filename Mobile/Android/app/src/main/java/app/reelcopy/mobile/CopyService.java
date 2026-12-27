package app.reelcopy.mobile;

import android.app.*;
import android.content.Intent;
import android.os.*;
import android.content.pm.ServiceInfo;

public final class CopyService extends Service {
    private static final int ID=411;
    private static final String CHANNEL="transfer";
    private PowerManager.WakeLock lock;
    private boolean running;
    private ReelApp app;
    @Override public IBinder onBind(Intent intent){return null;}
    @Override public int onStartCommand(Intent intent,int flags,int startId){
        if(running)return START_NOT_STICKY;
        app=(ReelApp)getApplication();
        NotificationManager manager=getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel(CHANNEL,"拷贝进度",NotificationManager.IMPORTANCE_LOW));
        Intent open=new Intent(this,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
        Notification n=new Notification.Builder(this,CHANNEL).setSmallIcon(R.drawable.ic_transfer)
            .setContentTitle("拓卡正在拷贝素材").setContentText("点按查看进度或暂停，请保持设备连接")
            .setContentIntent(PendingIntent.getActivity(this,0,open,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT))
            .setOngoing(true).build();
        if(Build.VERSION.SDK_INT>=29)startForeground(ID,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC);
        else startForeground(ID,n);
        if(!app.copying){stopSelf();return START_NOT_STICKY;}
        running=true;
        lock=getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"ReelCopy:Transfer");
        lock.acquire(6*60*60*1000L);
        app.runCopy(()->{running=false;release();stopForeground(STOP_FOREGROUND_REMOVE);stopSelf();});
        return START_NOT_STICKY;
    }
    private void release(){ if(lock!=null && lock.isHeld())lock.release();lock=null; }
    @Override public void onTimeout(int startId,int fgsType){ if(running)app.control.stop();release();stopSelf(); }
    @Override public void onDestroy(){if(running)app.control.stop();release();super.onDestroy();}
}
