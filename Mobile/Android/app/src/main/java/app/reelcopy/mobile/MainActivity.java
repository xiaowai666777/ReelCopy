package app.reelcopy.mobile;

import android.app.*;
import android.content.*;
import android.content.res.ColorStateList;
import android.graphics.*;
import android.graphics.drawable.*;
import android.net.Uri;
import android.os.*;
import android.text.*;
import android.text.method.ScrollingMovementMethod;
import android.util.Size;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.text.*;
import java.util.*;
import static app.reelcopy.mobile.Media.*;

public final class MainActivity extends Activity implements ReelApp.Listener {
    private static final int SRC=10,DST=11,EXPORT=12;
    static final int BG=0xff111318,PANEL=0xff1c2028,EDGE=0xff313641,FG=0xfff1f3f7,
        SOFT=0xffaab2c1, ORANGE=0xffffad62, GREEN=0xff75dabc, RED=0xffffa19a;
    static final int MATCH=-1,WRAP=-2;
    private ReelApp app;
    private LinearLayout holder;
    private ScrollView scroll;
    private TextView phase,progressText,counter,pause,start,summary,preview;
    private ProgressBar bar;
    private File exportFile;
    private final List<CheckBox> groupChecks=new ArrayList<>();
    private final List<Group> groupRows=new ArrayList<>();
    private CheckBox all;
    private boolean updating;

    @Override protected void onCreate(Bundle state){
        super.onCreate(state);
        app=(ReelApp)getApplication();
        if(state!=null && state.containsKey("report"))exportFile=new File(app.reportDir(),state.getString("report"));
        if(Build.VERSION.SDK_INT>=30)getWindow().setDecorFitsSystemWindows(false);
        FrameLayout root=new FrameLayout(this);
        root.setBackgroundColor(BG);
        if(Build.VERSION.SDK_INT>=30)root.setOnApplyWindowInsetsListener((v,insets)->{
            Insets i=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout()|WindowInsets.Type.ime());
            v.setPadding(i.left,i.top,i.right,i.bottom);return insets;
        });
        holder=column();
        int max=getResources().getDisplayMetrics().widthPixels>dp(640)?dp(620):MATCH;
        root.addView(holder,new FrameLayout.LayoutParams(max,MATCH,Gravity.CENTER_HORIZONTAL));
        setContentView(root);
    }
    @Override protected void onResume(){super.onResume();app.bind(this);render();}
    @Override protected void onPause(){app.bind(null);super.onPause();}
    @Override protected void onSaveInstanceState(Bundle state){
        if(exportFile!=null)state.putString("report",exportFile.getName());
        super.onSaveInstanceState(state);
    }
    @Override public void changed(boolean layout){ if(layout)render();else updateProgress(); }
    int dp(int value){return Math.round(getResources().getDisplayMetrics().density*value);}
    private LinearLayout column(){ LinearLayout l=new LinearLayout(this);l.setOrientation(LinearLayout.VERTICAL);return l; }
    private LinearLayout row(){ LinearLayout l=new LinearLayout(this);l.setGravity(Gravity.CENTER_VERTICAL);return l; }
    private void add(LinearLayout parent,View child,int top){
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(MATCH,WRAP);lp.topMargin=dp(top);parent.addView(child,lp);
    }
    private void grow(LinearLayout row,View child){row.addView(child,new LinearLayout.LayoutParams(0,WRAP,1));}
    private TextView text(String label,int sp,int color,boolean bold){
        TextView v=new TextView(this);v.setText(label);v.setTextSize(sp);v.setTextColor(color);
        v.setIncludeFontPadding(false);v.setLineSpacing(dp(2),1);
        if(bold)v.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));
        return v;
    }
    private TextView line(String label,int sp,int color,boolean bold){
        TextView t=text(label,sp,color,bold);t.setSingleLine(true);t.setEllipsize(TextUtils.TruncateAt.END);return t;
    }
    private GradientDrawable shape(int fill,int radius,int edge){
        GradientDrawable s=new GradientDrawable();s.setColor(fill);s.setCornerRadius(dp(radius));
        if(edge!=0)s.setStroke(Math.max(1,dp(1)),edge);
        return s;
    }
    private void action(View v,int fill,int radius,int edge,View.OnClickListener listener){
        v.setBackground(new RippleDrawable(ColorStateList.valueOf(0x22ffffff),shape(fill,radius,edge),null));
        v.setOnClickListener(listener); v.setFocusable(true);
    }
    private TextView button(String label,boolean primary,View.OnClickListener listener){
        TextView b=text(label,primary?16:14,primary?0xff24170b:FG,true);
        b.setGravity(Gravity.CENTER);b.setMinHeight(dp(primary?49:44));b.setPadding(dp(13),dp(9),dp(13),dp(9));
        action(b,primary?ORANGE:0xff292e39,12,0,listener);
        return b;
    }
    private TextView link(String label,View.OnClickListener listener){
        TextView b=text(label,14,ORANGE,true);b.setGravity(Gravity.CENTER);
        b.setMinHeight(dp(44));b.setMinWidth(dp(47));b.setPadding(dp(6),0,dp(6),0);
        action(b,0,9,0,listener);return b;
    }
    private LinearLayout card(){
        LinearLayout panel=column();panel.setPadding(dp(16),dp(14),dp(16),dp(14));
        panel.setBackground(shape(PANEL,16,EDGE));return panel;
    }
    private void divider(LinearLayout panel){
        View v=new View(this);v.setBackgroundColor(EDGE);
        panel.addView(v,new LinearLayout.LayoutParams(MATCH,1));
    }
    private CheckBox check(String label,boolean value){
        CheckBox c=new CheckBox(this);c.setText(label);c.setChecked(value);
        c.setTextSize(14);c.setTextColor(FG);c.setMinHeight(dp(44));c.setMinWidth(dp(42));return c;
    }
    private void render(){
        int y=scroll==null?0:scroll.getScrollY();
        holder.removeAllViews();groupChecks.clear();groupRows.clear();all=null;
        start=null;summary=null;bar=null;preview=null;
        LinearLayout top=row(); top.setPadding(dp(16),dp(6),dp(14),dp(5));
        ImageView icon=new ImageView(this);icon.setImageResource(R.drawable.reelcopy);
        top.addView(icon,new LinearLayout.LayoutParams(dp(39),dp(39)));
        TextView logo=text("ReelCopy",21,FG,true);logo.setPadding(dp(7),0,0,0);grow(top,logo);
        top.addView(link("拷贝记录",v->history()));
        add(holder,top,0);
        scroll=new ScrollView(this);
        scroll.setFillViewport(true);scroll.setVerticalScrollBarEnabled(false);
        holder.addView(scroll,new LinearLayout.LayoutParams(MATCH,0,1));
        LinearLayout body=column();body.setPadding(dp(18),dp(12),dp(18),dp(20));
        scroll.addView(body,new ScrollView.LayoutParams(MATCH,WRAP));
        LinearLayout heading=row();
        grow(heading,text(app.busy()?(app.scanning?"扫描素材":"传输任务"):"素材导入",25,FG,true));
        TextView shield=text("SHA-256",12,GREEN,true);shield.setPadding(dp(10),dp(5),dp(10),dp(5));
        shield.setBackground(shape(0xff16342f,8,0));heading.addView(shield);
        add(body,heading,0);
        if(app.busy()){renderProgress(body);return;}
        if(!app.message.isEmpty()){
            LinearLayout info=card();
            TextView note=text(app.message,14,app.message.startsWith("校验完成")?GREEN:ORANGE,true);
            add(info,note,0);
            if(!app.lastReport.isEmpty()){
                add(info,link("查看校验明细",v->report(new File(app.reportDir(),app.lastReport))),4);
            }
            add(body,info,14);
        }
        LinearLayout locations=card();
        locations.setPadding(dp(10),dp(4),dp(10),dp(4));
        add(locations,location(false),0);divider(locations);add(locations,location(true),0);
        add(body,locations,16);
        LinearLayout config=card();
        LinearLayout h=row();grow(h,text("整理方式",16,FG,true));
        h.addView(link("调整",v->configure()));add(config,h,0);
        config.setPadding(dp(16),dp(5),dp(11),dp(14));
        Settings s=app.settings;
        add(config,text(LAYOUTS[s.layout]+(s.layout==0?"   ·   "+GAPS[s.gap]:"")+
            (s.split?"   ·   按格式分目录":"")+(s.strict?"   ·   严格校验":""),13,SOFT,false),1);
        String path=s.project.isEmpty()?"":s.project+" / ";
        path+=s.layout==0?"拍摄日期 / 场次 01 / ":s.layout==1?"DCIM / ":"";
        path+=(s.split?"MOV / ":"")+(s.dated?"拍摄时间_":"")+"文件名.MOV";
        preview=text(path,12,0xffebc69e,false);
        add(config,preview,10);
        add(body,config,12);
        if(app.items.isEmpty()){
            TextView help=text("支持照片、RAW、视频、录音和附属文件。通过系统文件选择器打开手机目录或已连接的存储卡。",13,SOFT,false);
            help.setLineSpacing(dp(4),1);help.setPadding(dp(3),0,dp(3),0);add(body,help,20);
        }else{
            LinearLayout choose=row();
            grow(choose,text("拍摄场次  "+app.groups.size(),17,FG,true));
            all=check("全选",app.count()==app.items.size());choose.addView(all);
            all.setOnCheckedChangeListener((v,on)->{if(!updating){for(Item a:app.items)a.selected=on;selection();}});
            add(body,choose,12);
            for(Group g:app.groups)add(body,session(g),7);
        }
        if(!app.warnings.isEmpty())add(body,link("有 "+app.warnings.size()+" 项未纳入，查看详情",v->message("扫描提示",TextUtils.join("\n",app.warnings))),10);
        LinearLayout foot=row();
        foot.setBackgroundColor(PANEL);foot.setPadding(dp(18),dp(12),dp(18),dp(12));
        LinearLayout count=column();summary=line("",15,FG,true);add(count,summary,0);
        add(count,line("保留原件  ·  同名冲突自动编号",11,SOFT,false),5);
        grow(foot,count);
        start=button("",true,v->{
            if(app.source==null||app.items.isEmpty()){pick(false);return;}
            if(app.target==null){pick(true);return;}
            if(app.count()>0) confirm();
        });
        start.setMinWidth(dp(110));foot.addView(start);add(holder,foot,0);selection();
        if(y>0 && app.lastReport.isEmpty())scroll.post(()->scroll.scrollTo(0,y));
    }
    private LinearLayout location(boolean target) {
        Uri uri=target?app.target:app.source;
        LinearLayout l=row();l.setPadding(dp(6),dp(13),dp(6),dp(13));l.setMinimumHeight(dp(79));
        TextView badge=text(target?"存":"读",15,target?GREEN:ORANGE,true);
        badge.setBackground(shape(target?0xff17352f:0xff3b3029,10,0));badge.setGravity(Gravity.CENTER);
        l.addView(badge,new LinearLayout.LayoutParams(dp(38),dp(38)));
        LinearLayout label=column();label.setPadding(dp(12),0,dp(4),0);grow(l,label);
        add(label,line(target?"保存位置":"素材来源",12,SOFT,false),0);
        TextView value=line(uri==null?(target?"选择目标文件夹":"选择存储卡或文件夹"):Documents.label(uri),15,FG,true);
        value.setEllipsize(TextUtils.TruncateAt.MIDDLE);add(label,value,5);
        if(uri!=null && !target)l.addView(link("重扫",v->app.scan()));
        l.addView(text("›",25,SOFT,false));
        action(l,0,10,0,v->pick(target));return l;
    }
    private void selection(){
        updating=true;
        int n=app.count();
        if(preview!=null&&!app.items.isEmpty()){
            preview.setText("选中素材后可预览保存路径");
            for(Item a:app.items)if(a.selected){
                preview.setText(app.settings.folder(a).replace("/"," / ")+app.settings.name(a));break;
            }
        }
        if(all!=null)all.setChecked(n==app.items.size());
        for(int i=0;i<groupChecks.size();i++){
            Group g=groupRows.get(i);
            CheckBox c=groupChecks.get(i);
            c.setChecked(g.count()==g.items.size());c.setContentDescription(g.title+" 已选 "+g.count()+" 个");
        }
        if(start!=null){
            boolean select=app.items.isEmpty()||app.source==null;
            summary.setText(select?"等待选择素材":"已选 "+n+"  ·  "+app.volume());
            start.setText(select?"选择来源":app.target==null?"选择目标":"开始拷贝");
            boolean ok=select||app.target==null||n>0;
            start.setEnabled(ok);start.setAlpha(ok?1f:.45f);
        }
        updating=false;
    }
    private LinearLayout session(Group g){
        LinearLayout l=row();l.setPadding(dp(6),dp(7),dp(12),dp(7));
        CheckBox cb=check("",g.count()==g.items.size());l.addView(cb);groupChecks.add(cb);groupRows.add(g);
        cb.setOnCheckedChangeListener((v,on)->{if(!updating){for(Item a:g.items)a.selected=on;selection();}});
        LinearLayout info=column();grow(l,info);
        add(info,line(g.title+"    "+g.day,14,FG,true),0);
        add(info,line(g.timeRange()+"   ·   "+g.items.size()+" 个文件",12,SOFT,false),5);
        l.addView(text("›",22,SOFT,false));action(l,PANEL,12,EDGE,v->browse(g));return l;
    }
    private void confirm(){
        new AlertDialog.Builder(this).setTitle("确认拷贝 "+app.count()+" 个文件")
            .setMessage("来源  "+Documents.label(app.source)+"\n目标  "+Documents.label(app.target)+
                "\n共 "+app.volume()+"\n\n请保持设备连接。已存在且校验一致的文件会跳过。")
            .setPositiveButton("开始拷贝",(d,w)->app.start()).setNegativeButton("取消",null).show();
    }
    private void renderProgress(LinearLayout body){
        LinearLayout panel=card();
        phase=text("",17,FG,true);add(panel,phase,0);
        progressText=line("",14,SOFT,false);add(panel,progressText,12);
        bar=new ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal);bar.setMax(100);
        bar.setProgressTintList(ColorStateList.valueOf(ORANGE));bar.setIndeterminate(app.scanning);add(panel,bar,18);
        counter=text("",13,SOFT,false);add(panel,counter,10);
        add(body,panel,18);
        if(app.copying){
            add(body,text("保存到  "+Documents.label(app.target),14,SOFT,false),18);
            pause=button("",true,v->{app.control.pause(!app.control.paused);updateProgress();});
            add(body,pause,20);
        }else pause=null;
        add(body,button(app.scanning?"停止扫描":"停止拷贝",false,v->{
            if(app.scanning)app.control.stop();
            else new AlertDialog.Builder(this).setTitle("停止拷贝？").setMessage("已完成的副本会保留。再次开始时会核对已保存的文件。")
                .setNegativeButton("返回",null).setPositiveButton("停止",(d,w)->app.control.stop()).show();
        }),12);
        updateProgress();
    }
    private void updateProgress(){
        if(bar==null)return;
        boolean paused=app.control.paused;
        phase.setText(paused?"已暂停":app.phase);
        progressText.setText(app.currentName);
        if(pause!=null)pause.setText(paused?"继续拷贝":"暂停拷贝");
        bar.setProgress(app.percent);
        counter.setText(app.scanning?"已发现 "+app.current+" 个文件":app.percent+"%   ·   "+app.current+" / "+app.total+
            (app.bytes>0?"   ·   "+bytes(app.bytes):""));
    }
    private void pick(boolean dest){
        Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE);
        int flags=Intent.FLAG_GRANT_READ_URI_PERMISSION|Intent.FLAG_GRANT_PREFIX_URI_PERMISSION;
        if(dest)flags|=Intent.FLAG_GRANT_WRITE_URI_PERMISSION|Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION;
        i.addFlags(flags);
        try{startActivityForResult(i,dest?DST:SRC);}
        catch(ActivityNotFoundException e){message("无法选择文件夹","此设备缺少系统文件选择器");}
    }
    @Override protected void onActivityResult(int request,int result,Intent data){
        super.onActivityResult(request,result,data);
        if(result!=RESULT_OK||data==null||data.getData()==null)return;
        Uri uri=data.getData();
        if(request==EXPORT && exportFile!=null){
            File from=exportFile;app.worker.execute(()->{
                try(InputStream in=new FileInputStream(from);OutputStream out=getContentResolver().openOutputStream(uri,"w")){
                    if(out==null)throw new IOException("无法写入");
                    byte[] buf=new byte[16384];int read;
                    while((read=in.read(buf))>=0)out.write(buf,0,read);
                    runOnUiThread(()->Toast.makeText(this,"已导出记录",Toast.LENGTH_SHORT).show());
                }catch(Exception e){runOnUiThread(()->message("导出失败",ReelApp.error(e)));}
            });
        }else if(request==SRC||request==DST)app.pick(uri,request==DST,data.getFlags());
    }
    private void message(String title,String content){
        if(isFinishing()||isDestroyed())return;
        new AlertDialog.Builder(this).setTitle(title).setMessage(content).setPositiveButton("知道了",null).show();
    }
    private RadioGroup choices(String[] labels,int selected){
        RadioGroup group=new RadioGroup(this);group.setOrientation(LinearLayout.HORIZONTAL);
        for(int i=0;i<labels.length;i++){
            RadioButton b=new RadioButton(this);b.setId(View.generateViewId());b.setText(labels[i]);b.setTextSize(13);
            b.setMinHeight(dp(44));b.setTextColor(FG);
            group.addView(b,new RadioGroup.LayoutParams(0,WRAP,1));
            if(i==selected)b.setChecked(true);
        }
        return group;
    }
    private void configure(){
        Settings s=app.settings;
        LinearLayout box=column();box.setPadding(dp(18),dp(8),dp(18),dp(12));
        EditText project=new EditText(this);
        project.setSingleLine();project.setHint("项目名称（可选）");project.setText(s.project);
        project.setTextSize(16);project.setFilters(new InputFilter[]{new InputFilter.LengthFilter(64)});
        add(box,project,4);
        add(box,text("保存结构",13,SOFT,true),14);
        RadioGroup layout=choices(LAYOUTS,s.layout);add(box,layout,0);
        add(box,text("场次间隔",13,SOFT,true),10);
        RadioGroup gap=choices(GAPS,s.gap);add(box,gap,0);
        CheckBox split=check("按文件格式建子文件夹",s.split);
        CheckBox dated=check("文件名前加拍摄时间",s.dated);
        CheckBox strict=check("严格模式，额外复读来源",s.strict);
        add(box,split,6);add(box,dated,0);add(box,strict,0);
        add(box,text("每个新副本都会回读并校验 SHA-256。调整场次间隔会重新分组。",12,SOFT,false),4);
        ScrollView wrap=new ScrollView(this);wrap.addView(box);
        new AlertDialog.Builder(this).setTitle("整理方式").setView(wrap)
            .setPositiveButton("保存",(d,w)->{
                s.project=safe(project.getText().toString());
                s.split=split.isChecked();s.dated=dated.isChecked();s.strict=strict.isChecked();
                s.layout=layout.indexOfChild(layout.findViewById(layout.getCheckedRadioButtonId()));
                int newGap=gap.indexOfChild(gap.findViewById(gap.getCheckedRadioButtonId()));
                if(newGap!=s.gap){s.gap=newGap;app.groups=group(app.items,s.gap);}
                app.save();render();
            }).setNegativeButton("取消",null).show();
    }
    private void browse(Group group){
        LinearLayout panel=column();panel.setPadding(dp(14),dp(5),dp(14),0);
        EditText title=new EditText(this);title.setSingleLine();title.setTextSize(16);
        title.setText(group.title);title.setHint("场次名");add(panel,title,0);
        EditText search=new EditText(this);search.setHint("搜索文件名");search.setSingleLine();search.setTextSize(14);
        add(panel,search,0);
        LinearLayout tools=row();List<Item> visible=new ArrayList<>(group.items);
        Spinner filter=new Spinner(this);
        List<String> names=new ArrayList<>();names.add("全部");
        for(String s:KINDS)names.add(s);
        ArrayAdapter<String> adapter=new ArrayAdapter<>(this,android.R.layout.simple_spinner_dropdown_item,names);
        filter.setAdapter(adapter);grow(tools,filter);
        ListView list=new ListView(this);
        list.setDividerHeight(0);
        BaseAdapter rows=new BaseAdapter(){
            public int getCount(){return visible.size();}
            public Item getItem(int i){return visible.get(i);}
            public long getItemId(int i){return i;}
            public View getView(int i,View convertView,ViewGroup parent){
                LinearLayout l; ImageView thumb; TextView file,detail;CheckBox tick;
                if(convertView==null){
                    l=row();l.setPadding(dp(3),dp(7),0,dp(7));thumb=new ImageView(MainActivity.this);
                    thumb.setScaleType(ImageView.ScaleType.CENTER_CROP);thumb.setBackground(shape(0xff2b303a,6,0));
                    l.addView(thumb,new LinearLayout.LayoutParams(dp(52),dp(46)));
                    LinearLayout labels=column();labels.setPadding(dp(9),0,dp(3),0);grow(l,labels);
                    file=line("",14,FG,true);file.setEllipsize(TextUtils.TruncateAt.MIDDLE);
                    detail=line("",12,SOFT,false);add(labels,file,0);add(labels,detail,4);
                    tick=check("",false);tick.setFocusable(false);tick.setClickable(false);l.addView(tick);
                    l.setTag(new View[]{thumb,file,detail,tick});
                }else{
                    l=(LinearLayout)convertView;View[] v=(View[])l.getTag();
                    thumb=(ImageView)v[0];file=(TextView)v[1];detail=(TextView)v[2];tick=(CheckBox)v[3];
                }
                Item item=visible.get(i);
                file.setText(item.name);detail.setText(stamp(item.time,"HH:mm:ss")+"   ·   "+bytes(item.size));
                tick.setChecked(item.selected);
                if(!item.uri.equals(thumb.getTag())){
                    thumb.setImageDrawable(null);thumb.setTag(item.uri);
                    if(Build.VERSION.SDK_INT>=29 && item.kind!=SIDE)app.thumbnails.execute(()->{
                        try{
                            Bitmap image=getContentResolver().loadThumbnail(Uri.parse(item.uri),new Size(192,160),null);
                            runOnUiThread(()->{if(item.uri.equals(thumb.getTag()))thumb.setImageBitmap(image);});
                        }catch(Exception ignored){}
                    });
                }
                return l;
            }
        };
        list.setAdapter(rows);
        list.setOnItemClickListener((p,v,i,id)->{Item item=visible.get(i);item.selected=!item.selected;rows.notifyDataSetChanged();});
        Runnable refresh=()->{
            int i=filter.getSelectedItemPosition();
            String term=search.getText().toString().trim().toLowerCase(Locale.ROOT);
            visible.clear();
            for(Item item:group.items)if((i<=0||item.kind==i-1)&&item.name.toLowerCase(Locale.ROOT).contains(term))
                visible.add(item);
            rows.notifyDataSetChanged();
        };
        filter.setOnItemSelectedListener(new AdapterView.OnItemSelectedListener(){
            public void onItemSelected(AdapterView<?> p,View v,int i,long id){refresh.run();}
            public void onNothingSelected(AdapterView<?> p){}
        });
        search.addTextChangedListener(new TextWatcher(){
            public void beforeTextChanged(CharSequence s,int start,int count,int after){}
            public void onTextChanged(CharSequence s,int start,int before,int count){refresh.run();}
            public void afterTextChanged(Editable s){}
        });
        tools.addView(link("全选",v->{for(Item item:visible)item.selected=true;rows.notifyDataSetChanged();}));
        tools.addView(link("清空",v->{for(Item item:visible)item.selected=false;rows.notifyDataSetChanged();}));
        add(panel,tools,0);
        panel.addView(list,new LinearLayout.LayoutParams(MATCH,Math.min(dp(310),getResources().getDisplayMetrics().heightPixels*2/5)));
        AlertDialog dialog=new AlertDialog.Builder(this).setTitle(group.day+"   ·   "+group.items.size()+" 项")
            .setView(panel).setPositiveButton("完成",(d,w)->{
                String label=safe(title.getText().toString());
                if(!label.isEmpty()){group.title=label;for(Item a:group.items)a.session=group.day+"/"+label;}
            }).create();
        dialog.setOnDismissListener(d->render());dialog.show();
    }
    private void history(){
        File[] files=app.reportDir().listFiles((dir,name)->name.endsWith(".txt"));
        if(files==null || files.length==0){message("拷贝记录","完成任务后会在本机保留逐文件校验记录。");return;}
        Arrays.sort(files,(a,b)->b.getName().compareTo(a.getName()));
        String[] labels=new String[files.length];
        for(int i=0;i<files.length;i++)
            labels[i]=stamp(files[i].lastModified(),"yyyy-MM-dd    HH:mm:ss")+"      "+bytes(files[i].length());
        new AlertDialog.Builder(this).setTitle("拷贝记录").setItems(labels,(d,w)->report(files[w]))
            .setNegativeButton("关闭",null).show();
    }
    private void report(File file){
        String content;
        try(Reader input=new InputStreamReader(new FileInputStream(file),"UTF-8")){
            char[] buf=new char[65536];
            int n=input.read(buf);
            content=n<0?"暂无记录":new String(buf,0,n)+(n==buf.length?"\n内容较长，导出可查看全部明细。":"");
        }catch(IOException e){message("记录不可用",e.getMessage());return;}
        TextView value=text(content,13,FG,false);value.setPadding(dp(20),dp(14),dp(20),dp(10));
        value.setTextIsSelectable(true);value.setMovementMethod(ScrollingMovementMethod.getInstance());
        ScrollView container=new ScrollView(this);container.addView(value);
        new AlertDialog.Builder(this).setTitle("校验明细").setView(container).setNegativeButton("关闭",null)
            .setPositiveButton("导出记录",(d,w)->{
                exportFile=file;
                Intent i=new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("text/plain").putExtra(Intent.EXTRA_TITLE,"ReelCopy-"+file.getName());
                try{startActivityForResult(i,EXPORT);}catch(ActivityNotFoundException e){message("无法导出","此设备没有可用的文件选择器");}
            }).show();
    }
}
