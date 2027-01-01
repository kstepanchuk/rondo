// Radial geometry is adapted from Sweetch by Metamorfolog and mmmorozov (MIT).
// See THIRD-PARTY-NOTICES.md and LICENSE-Sweetch.txt.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

namespace Rondo.Windows
{
    internal static class Native
    {
        [DllImport("user32.dll")] internal static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll")] internal static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll",CharSet=CharSet.Unicode)] internal static extern int GetClassName(IntPtr hwnd,StringBuilder name,int limit);
        [DllImport("user32.dll")] internal static extern bool RegisterHotKey(IntPtr hwnd,int id,uint modifiers,uint key);
        [DllImport("user32.dll")] internal static extern bool UnregisterHotKey(IntPtr hwnd,int id);
        [DllImport("user32.dll")] internal static extern bool SetProcessDPIAware();
                [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)]
        struct ShellInfo {public IntPtr Icon; public int Index; public uint Attr; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=260)] public string Name; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=80)] public string Type;}
        [DllImport("shell32.dll",CharSet=CharSet.Unicode)] static extern IntPtr SHGetFileInfo(string path,uint attr,out ShellInfo info,uint size,uint flags);
        [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr icon);
        internal static Icon FileTypeIcon(string path)
        {
            // Use extension/type attributes, not the file itself or third-party preview handlers.
            var type="file"+Path.GetExtension(path); ShellInfo info;
            if(SHGetFileInfo(type,0x80,out info,(uint)Marshal.SizeOf(typeof(ShellInfo)),0x100|0x10)!=IntPtr.Zero&&info.Icon!=IntPtr.Zero)
                try{return (Icon)Icon.FromHandle(info.Icon).Clone();}finally{DestroyIcon(info.Icon);}
            return null;
        }
        internal static bool Down(int key) { return (GetAsyncKeyState(key)&0x8000)!=0; }
        internal static bool ExplorerWindow(IntPtr hwnd)
        {
            var name=new StringBuilder(128); GetClassName(hwnd,name,name.Capacity);
            return name.ToString()=="CabinetWClass" || name.ToString()=="ExploreWClass" || name.ToString()=="Progman" || name.ToString()=="WorkerW";
        }
        internal static string[] ExplorerSelection(IntPtr hwnd)
        {
            if(!ExplorerWindow(hwnd))return new string[0];
            try {
                dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
                dynamic windows=shell.Windows();
                for(int i=0;i<(int)windows.Count;i++){
                    dynamic win=windows.Item(i);
                    if(win==null || Convert.ToInt64(win.HWND)!=hwnd.ToInt64())continue;
                    dynamic items=win.Document.SelectedItems();
                    var paths=new List<string>();
                    for(int j=0;j<(int)items.Count;j++){
                        string p=items.Item(j).Path;
                        if(!String.IsNullOrEmpty(p) && File.Exists(p))paths.Add(p);
                    }
                    if(paths.Count>0)return paths.ToArray();
                }
            } catch { }
            return new string[0];
        }
    }

    internal enum WheelMode { Convert, Tools, Actions }
    internal sealed class WheelCommand
    {
        internal readonly string Id, Title, Detail, Glyph;
        internal readonly Conversion Conversion;
        internal WheelCommand(string id,string title,string detail,string glyph,Conversion conversion=null)
        { Id=id; Title=title; Detail=detail; Glyph=glyph; Conversion=conversion; }
    }

    // Only the mouse drag and modifier tap gesture are observed; no ordinary keystrokes are stored.
    internal sealed class GestureInput : IDisposable
    {
        [StructLayout(LayoutKind.Sequential)] struct PT {public int X,Y;}
        [StructLayout(LayoutKind.Sequential)] struct Mouse {public PT Point;public uint Data,Flags,Time;public UIntPtr Extra;}
        [StructLayout(LayoutKind.Sequential)] struct Keyboard {public uint Key,Scan,Flags,Time;public UIntPtr Extra;}
        [StructLayout(LayoutKind.Sequential)] struct MSG {public IntPtr Hwnd;public uint Message;public UIntPtr WParam;public IntPtr LParam;public uint Time;public PT Pt;public uint Private;}
        delegate IntPtr Proc(int code,IntPtr wp,IntPtr lp);
        [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int type,Proc proc,IntPtr module,uint thread);
        [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
        [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook,int code,IntPtr wp,IntPtr lp);
        [DllImport("user32.dll")] static extern int GetMessage(out MSG msg,IntPtr hwnd,uint min,uint max);
        [DllImport("user32.dll")] static extern bool PeekMessage(out MSG msg,IntPtr hwnd,uint min,uint max,uint remove);
        [DllImport("user32.dll")] static extern bool PostThreadMessage(uint thread,uint msg,UIntPtr wp,IntPtr lp);
        [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
        [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
        readonly Proc keyProc,mouseProc;
        readonly Control dispatch;
        readonly int thresholdX,thresholdY;
        Thread thread;
        uint threadId;
        IntPtr keyHook,mouseHook;
        bool left,dragging;
        int pending=-1;
        Point anchor,cursor;
        internal event Action<WheelMode,Point> Tapped;
        internal event Action Released;
        internal event Action Escaped;
        internal event Action<Point> Pressed; internal event Action<int> Scrolled;
        internal bool Running {get;private set;}
        internal GestureInput(Control target)
        {
            dispatch=target;
            thresholdX=Math.Max(4,SystemInformation.DragSize.Width*2);thresholdY=Math.Max(4,SystemInformation.DragSize.Height*2);
            keyProc=KeyHook;mouseProc=MouseHook;
            using(var ready=new ManualResetEventSlim()){
                thread=new Thread(()=>{
                    threadId=GetCurrentThreadId(); MSG msg; PeekMessage(out msg,IntPtr.Zero,0,0,0);
                    var mod=GetModuleHandle(null);
                    keyHook=SetWindowsHookEx(13,keyProc,mod,0);mouseHook=SetWindowsHookEx(14,mouseProc,mod,0);
                    Running=keyHook!=IntPtr.Zero&&mouseHook!=IntPtr.Zero;ready.Set();
                    try{if(Running)while(GetMessage(out msg,IntPtr.Zero,0,0)>0){}}
                    finally{if(keyHook!=IntPtr.Zero)UnhookWindowsHookEx(keyHook);if(mouseHook!=IntPtr.Zero)UnhookWindowsHookEx(mouseHook);}
                }){IsBackground=true,Name="Rondo gesture"};
                thread.Start();ready.Wait();
            }
        }
        void Post(Action action){try{if(dispatch.IsHandleCreated&&!dispatch.IsDisposed)dispatch.BeginInvoke(action);}catch(InvalidOperationException){}}
        static int Modifier(uint vk){if(vk==0x10||vk==0xA0||vk==0xA1)return 0;if(vk==0x11||vk==0xA2||vk==0xA3)return 1;if(vk==0x12||vk==0xA4||vk==0xA5)return 2;return -1;}
        IntPtr KeyHook(int code,IntPtr wp,IntPtr lp)
        {
            try{
                if(code>=0){
                    var data=(Keyboard)Marshal.PtrToStructure(lp,typeof(Keyboard));
                    var mode=Modifier(data.Key); if(mode>=0 && left){cursor=Cursor.Position;if(!dragging&&(Math.Abs(cursor.X-anchor.X)>thresholdX||Math.Abs(cursor.Y-anchor.Y)>thresholdY))dragging=true;}
                    int message=wp.ToInt32();
                    bool down=message==0x100||message==0x104;
                    bool up=message==0x101||message==0x105;
                    if(down){
                        if(mode<0){pending=-1;if(data.Key==0x1B)Post(()=>{if(Escaped!=null)Escaped();});}
                        else if(dragging&&pending!=mode)pending=mode;
                    }else if(up){
                        if(mode>=0&&pending==mode&&dragging){Point point=cursor;int m=mode;Post(()=>{if(Tapped!=null)Tapped((WheelMode)m,point);});}
                        pending=-1;
                    }
                }
            }catch{}
            return CallNextHookEx(IntPtr.Zero,code,wp,lp);
        }
        IntPtr MouseHook(int code,IntPtr wp,IntPtr lp)
        {
            try{
                if(code>=0){
                    var data=(Mouse)Marshal.PtrToStructure(lp,typeof(Mouse));cursor=new Point(data.Point.X,data.Point.Y);
                    switch(wp.ToInt32()){
                        case 0x201: left=true;dragging=false;pending=-1;anchor=cursor;goto case 0x204;
                        case 0x204: case 0x207: var p=cursor;Post(()=>{if(Pressed!=null)Pressed(p);});break;
                        case 0x200: if(left&&!dragging&&(Math.Abs(cursor.X-anchor.X)>thresholdX||Math.Abs(cursor.Y-anchor.Y)>thresholdY))dragging=true;break;
                        case 0x20A: if(dragging){var delta=unchecked((short)(data.Data>>16));Post(()=>{if(Scrolled!=null)Scrolled(delta);});}break;
                        case 0x202:left=false;dragging=false;pending=-1;Post(()=>{if(Released!=null)Released();});break;
                    }
                }
            }catch{}
            return CallNextHookEx(IntPtr.Zero,code,wp,lp);
        }
        public void Dispose(){if(thread!=null){if(Running)PostThreadMessage(threadId,0x12,UIntPtr.Zero,IntPtr.Zero);thread.Join(1000);thread=null;}Running=false;}
    }

    internal sealed class RadialWheel : Form
    {
        internal readonly Action<string[],WheelCommand> Chosen;
        string[] paths=new string[0];
        WheelCommand[] operations=new WheelCommand[0], allOperations=new WheelCommand[0]; int page=0; readonly System.Windows.Forms.Timer pageTimer=new System.Windows.Forms.Timer{Interval=550}; bool pageLocked;
        int hovered=-1;
        bool dragging,finalizing,dark,repeat;
        internal WheelMode Mode {get;private set;}
        internal WheelCommand Last {get;set;}
        internal int ThemeChoice {get;set;}  // 0 system / 1 dark / 2 light
        const float SizeD=442, Center=221, Inner=80, Outer=196, Rim=9, Gap=6, Corner=11;
        float scale=1; Icon fileIcon; string iconExtension;
        System.Windows.Forms.Timer animate;
        DateTime appear;
        internal bool Dragging {get{return dragging;}}
        internal bool Finalizing {get{return finalizing;}}
        internal RadialWheel(Action<string[],WheelCommand> chosen)
        {
            Chosen=chosen;Text="Rondo - Radial";Icon=AppIcon.Value;
            FormBorderStyle=FormBorderStyle.None;ShowInTaskbar=false;TopMost=true;
            StartPosition=FormStartPosition.Manual;AutoScaleMode=AutoScaleMode.None;
            DoubleBuffered=true;KeyPreview=true;AllowDrop=true;
            using(var g=Graphics.FromHwnd(IntPtr.Zero))scale=Math.Max(.8f,Math.Min(2f,g.DpiX/96f));
            ClientSize=new Size((int)(SizeD*scale),(int)(SizeD*scale));
            // Opaque hit region matches the disc; everything outside is click-through.
            using(var p=new GraphicsPath()){
                p.AddEllipse(9*scale,9*scale,424*scale,424*scale);
                Region=new Region(p);
            }
            animate=new System.Windows.Forms.Timer{Interval=16};
            animate.Tick+=(s,e)=>{Invalidate();if((DateTime.UtcNow-appear).TotalMilliseconds>220)animate.Stop();};
            DragEnter+=OnDrag;DragOver+=OnDrag; MouseWheel+=(s,e)=>PageBy(e.Delta<0?1:-1); pageTimer.Tick+=(s,e)=>{pageTimer.Stop();if(IsMore(hovered)&&!pageLocked){pageLocked=true;PageBy(1);}};
            DragLeave+=(s,e)=>SetHover(-1);
            DragDrop+=OnDrop;
            MouseMove+=(s,e)=>{if(!dragging)SetHover(IndexAt(e.Location));};
            MouseLeave+=(s,e)=>{if(!dragging)SetHover(-1);};
            MouseUp+=(s,e)=>{if(dragging)return;int tab=TabAt(e.Location);int i=IndexAt(e.Location);
                if(e.Button==MouseButtons.Left&&tab>=0)SwitchTo((WheelMode)tab);
                else if(e.Button==MouseButtons.Left&&i>=0)Choose(i,paths);else Dismiss();};
            Deactivate+=(s,e)=>{if(!dragging&&!finalizing)Dismiss();};
            KeyDown+=(s,e)=>{
                if(e.KeyCode==Keys.Escape){Dismiss();e.Handled=true;}
                else if(!dragging&&e.KeyCode==Keys.Tab){SwitchTo((WheelMode)(((int)Mode+(e.Shift?2:1))%3));e.Handled=true;}
                else if(!dragging&&e.KeyCode==Keys.R){ToggleRepeat();e.Handled=true;}
                else if(!dragging && (e.KeyCode==Keys.Left||e.KeyCode==Keys.Down||e.KeyCode==Keys.Right||e.KeyCode==Keys.Up) && operations.Length>0) {
                    int delta=(e.KeyCode==Keys.Left||e.KeyCode==Keys.Up)?-1:1;
                    SetHover(hovered<0?0:(hovered+delta+operations.Length)%operations.Length);e.Handled=true;
                }else if(!dragging&&(e.KeyCode==Keys.Enter||e.KeyCode==Keys.Space)&&hovered>=0){Choose(hovered,paths);e.Handled=true;}
                else if(!dragging&&e.KeyCode>=Keys.D1&&e.KeyCode<=Keys.D9){int i=(int)e.KeyCode-(int)Keys.D1;if(i<operations.Length)Choose(i,paths);e.Handled=true;}
            };
        }
        protected override bool ShowWithoutActivation {get{return dragging;}}
        protected override CreateParams CreateParams {get{var cp=base.CreateParams;cp.ExStyle|=0x80;if(dragging)cp.ExStyle|=0x08000000;return cp;}}
        protected override void WndProc(ref Message m){if(dragging&&m.Msg==0x21){m.Result=(IntPtr)3;return;}base.WndProc(ref m);}
        internal static Conversion[] ForFiles(string[] files)
        {
            if(files==null || files.Length==0)return Core.AllFormats.Where(f=>f.Mode==WheelMode.Convert).ToArray();
            return Core.AllFormats.Where(f=>f.Mode==WheelMode.Convert&&files.All(p=>Core.Matches(p,f))).ToArray();
        }
        internal static WheelCommand[] CommandsFor(WheelMode mode,string[] files)
        {
            if(files==null||files.Length==0)return new WheelCommand[0];
            if(mode==WheelMode.Convert)return BatchTools.Commands(mode,files).Concat(ForFiles(files).Select(f=>new WheelCommand(f.Command,f.Title,f.Detail,"\uE8A5",f))).ToArray();
            if(files.Any(p=>!File.Exists(p)))return new WheelCommand[0];
            var special=Core.AllFormats.Where(f=>f.Mode==mode&&files.All(p=>Core.Matches(p,f)))
                .Select(f=>new WheelCommand(f.Command,f.Title,f.Detail,"\uE8A5",f));
            if(mode==WheelMode.Tools)return BatchTools.Commands(mode,files).Concat(special).Concat(new[]{
                new WheelCommand("sha256","SHA-256","Хеш файла","\uE8D7"),
                new WheelCommand("utf8","UTF-8","Проверить текст","\uE8D2"),
                new WheelCommand("details","Сведения","Размер и тип","\uE946")
            }).ToArray();
            return BatchTools.Commands(mode,files).Concat(special).Concat(new[]{
                new WheelCommand("path","Копировать путь","В буфер обмена","\uE8C8"),
                new WheelCommand("folder","Открыть папку","Проводник","\uE8B7")
            }).ToArray();
        }
        void LoadOperations()
        {
            allOperations=CommandsFor(Mode,paths);
            if(repeat){var match=Last==null?null:allOperations.FirstOrDefault(o=>o.Id==Last.Id);allOperations=match==null?new WheelCommand[0]:new[]{match};}
            page=0;pageLocked=false;ShowPage();
        }
        internal static WheelCommand[] PageOf(WheelCommand[] all,int page)
        {
            if(all.Length<=8)return all;
            int pages=(all.Length+6)/7;
            return all.Skip(page*7).Take(7).Concat(new[]{new WheelCommand("__more","Ещё",(page+1)+"/"+pages,"\uE76C")}).ToArray();
        }
        void ShowPage(){
            pageTimer.Stop();operations=PageOf(allOperations,page);
            hovered=-1;appear=DateTime.UtcNow;animate.Start();Invalidate();
        }
        internal void PageBy(int delta){
            if(allOperations.Length<=8)return;int pages=(allOperations.Length+6)/7;
            page=(page+delta+pages)%pages;ShowPage();
        }
        bool IsMore(int i){return i>=0&&i<operations.Length&&operations[i].Id=="__more";}
        void Theme()
        {
            dark=ThemeChoice==1;
            if(ThemeChoice==0){try{using(var k=Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))dark=k==null||(int)k.GetValue("AppsUseLightTheme",0)==0;}catch{dark=true;}}
        }
        internal void ShowAt(Point pointer,string[] files,bool forDrag,WheelMode mode=WheelMode.Convert)
        {
            if(Visible)Dismiss();
            if(dragging!=forDrag){dragging=forDrag;if(IsHandleCreated)RecreateHandle();}
            Theme();Mode=mode;repeat=false;finalizing=false;
            SetFiles(files??new string[0]);
            var bounds=Screen.FromPoint(pointer).WorkingArea;
            Location=new Point(Math.Max(bounds.Left,Math.Min(pointer.X-(int)(Center*scale),bounds.Right-Width)),Math.Max(bounds.Top,Math.Min(pointer.Y-(int)(Center*scale),bounds.Bottom-Height)));
            Show();if(!dragging){Activate();if(operations.Length>0)SetHover(0);}
        }
        internal void SwitchTo(WheelMode mode){Mode=mode;repeat=false;LoadOperations();}
        internal void ToggleRepeat(){repeat=!repeat;LoadOperations();}
        internal void Dismiss(){if(Visible)Hide();animate.Stop();pageTimer.Stop();hovered=-1;paths=new string[0];operations=new WheelCommand[0];finalizing=false;}
                void SetFiles(string[] files){
            paths=files;
            string ext=files.Length==0?null:Path.GetExtension(files[0]);
            if(ext!=iconExtension){if(fileIcon!=null)fileIcon.Dispose();fileIcon=null;iconExtension=ext;if(ext!=null){try{fileIcon=Native.FileTypeIcon(files[0]);}catch{}}}
            LoadOperations();
        }
        internal static int SectorIndex(float x,float y,int count)
        {
            double dx=x-Center,dy=y-Center,r=Math.Sqrt(dx*dx+dy*dy);
            if(count==0||r<=Inner||r>=Outer+Rim)return -1;
            double theta=(Math.Atan2(dx,-dy)*180/Math.PI+360)%360,step=360.0/count;
            return ((int)(((theta+step/2)%360)/step))%count;
        }
        int IndexAt(Point p){return SectorIndex(p.X/scale,p.Y/scale,operations.Length);}
        int TabAt(Point p){
            float x=p.X/scale,y=p.Y/scale;
            if(y<Center+38||y>Center+60||x<Center-61||x>Center+61)return -1;
            return Math.Min(2,(int)((x-(Center-61))/41));
        }
        void SetHover(int index){if(index==hovered)return;hovered=index;pageTimer.Stop();if(!IsMore(index))pageLocked=false;else if(dragging&&!pageLocked)pageTimer.Start();Invalidate();}
        static string[] Payload(IDataObject data)
        {
            try{if(data!=null&&data.GetDataPresent(DataFormats.FileDrop,false))return ((string[])data.GetData(DataFormats.FileDrop,false)??new string[0]).Where(p=>!String.IsNullOrWhiteSpace(p)).ToArray();}catch{}
            return new string[0];
        }
        void OnDrag(object sender,DragEventArgs e)
        {
            if(!dragging||finalizing){e.Effect=DragDropEffects.None;return;}
            var files=Payload(e.Data);
            if(files.Length==0){SetHover(-1);e.Effect=DragDropEffects.None;return;}
            if(!files.SequenceEqual(paths,StringComparer.OrdinalIgnoreCase))SetFiles(files);
            int i=IndexAt(PointToClient(new Point(e.X,e.Y)));SetHover(i);
            e.Effect=i>=0&&(e.AllowedEffect&DragDropEffects.Copy)!=0?DragDropEffects.Copy:DragDropEffects.None;
        }
        void OnDrop(object sender,DragEventArgs e)
        {
            e.Effect=DragDropEffects.None;
            if(!dragging||finalizing||(e.AllowedEffect&DragDropEffects.Copy)==0){Dismiss();return;}
            var actual=Payload(e.Data);
            if(actual.Length==0){Dismiss();return;}
            if(!actual.SequenceEqual(paths,StringComparer.OrdinalIgnoreCase))SetFiles(actual);
            int i=IndexAt(PointToClient(new Point(e.X,e.Y)));
            if(i<0||IsMore(i)){Dismiss();return;}
            e.Effect=DragDropEffects.Copy;var op=operations[i];finalizing=true;
            BeginInvoke((Action)(()=>{Dismiss();Chosen(actual,op);}));
        }
        void Choose(int index,string[] files)
        {
            if(index<0||index>=operations.Length||files.Length==0){Dismiss();return;}
            if(IsMore(index)){PageBy(1);return;}var op=operations[index];var copy=files.ToArray();Dismiss();Chosen(copy,op);
        }
        static GraphicsPath Rounded(RectangleF r,float radius)
        {
            float d=radius*2;var p=new GraphicsPath();
            p.AddArc(r.X,r.Y,d,d,180,90);p.AddArc(r.Right-d,r.Y,d,d,270,90);p.AddArc(r.Right-d,r.Bottom-d,d,d,0,90);p.AddArc(r.X,r.Bottom-d,d,d,90,90);p.CloseFigure();return p;
        }
        // Sweetch WheelWindow.Sector: constant physical gap, outer/inner corners, centred sectors.
        static double Deg(double r){return r*180/Math.PI;}
        static double Rad(double d){return d*Math.PI/180;}
        static PointF Polar(double r,double degrees){return new PointF(Center+(float)(r*Math.Sin(Rad(degrees))),Center-(float)(r*Math.Cos(Rad(degrees))));}
        static double Edge(double r,double a,int side){return a+side*Deg(Math.Asin(Gap/2/r));}
        static void Quad(GraphicsPath p,PointF start,PointF ctrl,PointF end)
        {
            p.AddBezier(start,new PointF(start.X+(ctrl.X-start.X)*2/3,start.Y+(ctrl.Y-start.Y)*2/3),new PointF(end.X+(ctrl.X-end.X)*2/3,end.Y+(ctrl.Y-end.Y)*2/3),end);
        }
        static GraphicsPath Sector(double a0,double a1)
        {
            double os=Edge(Outer,a0,1),oe=Edge(Outer,a1,-1),Is=Edge(Inner,a0,1),Ie=Edge(Inner,a1,-1);
            double co=Math.Min(Corner,Rad(oe-os)*Outer*.45),ci=Math.Min(Corner*.7,Rad(Ie-Is)*Inner*.45);
            double dO=Deg(co/Outer),dI=Deg(ci/Inner);
            var p=new GraphicsPath();
            var start=Polar(Outer,os+dO);
            p.AddArc(Center-Outer,Center-Outer,2*Outer,2*Outer,(float)(os+dO-90),(float)(oe-os-2*dO));
            var a=Polar(Outer-co,Edge(Outer-co,a1,-1));
            Quad(p,Polar(Outer,oe-dO),Polar(Outer,oe),a);
            var b=Polar(Inner+ci,Edge(Inner+ci,a1,-1));
            p.AddLine(a,b);Quad(p,b,Polar(Inner,Ie),Polar(Inner,Ie-dI));
            p.AddArc(Center-Inner,Center-Inner,2*Inner,2*Inner,(float)(Ie-dI-90),(float)(Is-Ie+2*dI));
            a=Polar(Inner+ci,Edge(Inner+ci,a0,1));Quad(p,Polar(Inner,Is+dI),Polar(Inner,Is),a);
            b=Polar(Outer-co,Edge(Outer-co,a0,1));p.AddLine(a,b);
            Quad(p,b,Polar(Outer,os),start);p.CloseFigure();return p;
        }
        static GraphicsPath Ring(){var p=new GraphicsPath(FillMode.Alternate);p.AddEllipse(Center-Outer,Center-Outer,2*Outer,2*Outer);p.AddEllipse(Center-Inner,Center-Inner,2*Inner,2*Inner);return p;}
        static void Label(Graphics g,string value,Font font,Color color,RectangleF bounds)
        {
            using(var b=new SolidBrush(color))using(var sf=new StringFormat{Alignment=StringAlignment.Center,LineAlignment=StringAlignment.Center,Trimming=StringTrimming.EllipsisCharacter,FormatFlags=StringFormatFlags.NoWrap})g.DrawString(value,font,b,bounds,sf);
        }
        static Color Mix(Color a,Color b,float t){return Color.FromArgb((int)(a.R+(b.R-a.R)*t),(int)(a.G+(b.G-a.G)*t),(int)(a.B+(b.B-a.B)*t));}
        protected override void OnPaint(PaintEventArgs e){DrawWheel(e.Graphics);}
        string FileDetail()
        {
            if(paths.Length==0)return "Перетащите файл сюда";
            if(paths.Length>1)return paths.Length+" файлов";
            return Path.GetFileName(paths[0]);
        }
        string DetailSize(){
            if(paths.Length!=1)return paths.Length>1?"Выбрано файлов: "+paths.Length:"";
            try{long n=new FileInfo(paths[0]).Length;return n<1024?n+" Б":n<1048576?(n/1024.0).ToString("0.#")+" КБ":(n/1048576.0).ToString("0.#")+" МБ";}catch{return "";}
        }
        internal void DrawWheel(Graphics g)
        {
            g.SmoothingMode=SmoothingMode.AntiAlias;g.TextRenderingHint=System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;g.ScaleTransform(scale,scale);
            Color bg=dark?Color.FromArgb(12,12,15):Color.FromArgb(237,246,255);
            Color slice=dark?Color.FromArgb(32,32,37):Color.White;
            Color hub=dark?Color.FromArgb(16,16,20):Color.FromArgb(244,250,255);
            Color accent=dark?Color.FromArgb(235,36,64):Color.FromArgb(23,113,203);
            Color accent2=dark?Color.FromArgb(172,16,45):Color.FromArgb(66,165,239);
            Color text=dark?Color.FromArgb(250,246,247):Color.FromArgb(21,41,64);
            Color muted=dark?Color.FromArgb(170,157,163):Color.FromArgb(85,109,133);
            Color edge=dark?Color.FromArgb(60,40,47):Color.FromArgb(185,210,230);
            Color track=dark?Color.FromArgb(45,43,48):Color.FromArgb(221,235,247);
            g.Clear(bg);
            using(var b=new SolidBrush(bg))g.FillEllipse(b,16,16,410,410);
            using(var pen=new Pen(edge))g.DrawEllipse(pen,16,16,410,410);
            using(var fBig=new Font("Segoe UI",19,FontStyle.Bold,GraphicsUnit.Pixel))
            using(var fTitle=new Font("Segoe UI",13,FontStyle.Bold,GraphicsUnit.Pixel))
            using(var fSmall=new Font("Segoe UI",10.5f,FontStyle.Regular,GraphicsUnit.Pixel))
            using(var fHub=new Font("Segoe UI",16,FontStyle.Bold,GraphicsUnit.Pixel))
            using(var fGlyph=new Font("Segoe MDL2 Assets",20,FontStyle.Regular,GraphicsUnit.Pixel))
            using(var fIcon=new Font("Segoe MDL2 Assets",25,FontStyle.Regular,GraphicsUnit.Pixel)){
                int n=operations.Length;double step=360.0/Math.Max(1,n);float labelR=Inner+(Outer-Inner)*.54f;
                if(n==0){using(var ring=Ring())using(var b=new SolidBrush(slice))g.FillPath(b,ring);}
                for(int i=0;i<n;i++){
                    var op=operations[i];bool on=i==hovered;double mid=i*step;
                    float progress=(float)Math.Max(0,Math.Min(1,((DateTime.UtcNow-appear).TotalMilliseconds-i*14)/170));
                    float grow=.82f+.18f*(1-(float)Math.Pow(1-progress,3));
                    var state=g.Save();
                    float dx=on&&n>1?(float)(7*Math.Sin(Rad(mid))):0,dy=on&&n>1?(float)(-7*Math.Cos(Rad(mid))):0;
                    g.TranslateTransform(Center+dx,Center+dy);g.ScaleTransform(grow,grow);g.TranslateTransform(-Center,-Center);
                    using(var sector=n==1?Ring():Sector(mid-step/2,mid+step/2)){
                        if(on){using(var glow=new Pen(Color.FromArgb(80,accent),5))g.DrawPath(glow,sector);using(var brush=new LinearGradientBrush(new RectangleF(20,20,402,402),accent,accent2,45))g.FillPath(brush,sector);}
                        else{using(var brush=new SolidBrush(slice))g.FillPath(brush,sector);using(var pen=new Pen(edge,0.8f))g.DrawPath(pen,sector);}
                    }
                    var c=Polar(labelR,mid);
                    float labelW=n<=2?120:Math.Max(48,Math.Min(110,(float)(2*labelR*Math.Sin(Rad(step/2))*.84)));
                    Color fg=on?Color.White:text,sub=on?Color.White:muted;
                    if(op.Conversion!=null&&op.Conversion.Mode==WheelMode.Convert){
                        Label(g,op.Title,fBig,fg,new RectangleF(c.X-labelW/2,c.Y-18,labelW,24));
                        Label(g,op.Detail,fSmall,sub,new RectangleF(c.X-labelW/2,c.Y+7,labelW,15));
                    }else{
                        Label(g,op.Glyph,fGlyph,fg,new RectangleF(c.X-labelW/2,c.Y-28,labelW,23));
                        Label(g,op.Title,fTitle,fg,new RectangleF(c.X-labelW/2,c.Y-1,labelW,20));
                        Label(g,op.Detail,fSmall,sub,new RectangleF(c.X-labelW/2,c.Y+20,labelW,14));
                    }
                    g.Restore(state);
                }
                using(var b=new SolidBrush(hub))g.FillEllipse(b,Center-74,Center-74,148,148);
                using(var pen=new Pen(edge))g.DrawEllipse(pen,Center-74,Center-74,148,148);
                string title=repeat?"Повторить":Mode==WheelMode.Convert?"Конвертация":Mode==WheelMode.Tools?"Инструменты":"Действия";
                string detail=repeat?(n>0?operations[0].Title:"Нет подходящего действия"):n==0&&paths.Length>0?"Нет операций":FileDetail();
                if(hovered>=0){title=operations[hovered].Title;detail=operations[hovered].Conversion!=null&&paths.Length==1?Path.GetFileNameWithoutExtension(paths[0])+"."+operations[hovered].Conversion.Target:operations[hovered].Detail;}
                string glyph=repeat?"\uE8EE":paths.Length==0?"\uE8C8":Mode==WheelMode.Convert?"\uE8A5":Mode==WheelMode.Tools?"\uE90F":"\uE72D";
                if(!repeat&&fileIcon!=null)g.DrawIcon(fileIcon,new Rectangle((int)Center-16,(int)Center-59,32,32));else Label(g,glyph,fIcon,accent,new RectangleF(Center-25,Center-57,50,31));
                Label(g,title,fHub,text,new RectangleF(Center-66,Center-23,132,27));
                Label(g,detail,fSmall,muted,new RectangleF(Center-66,Center+5,132,18));
                Label(g,hovered<0?DetailSize():"",fSmall,muted,new RectangleF(Center-66,Center+20,132,14));
                using(var pill=Rounded(new RectangleF(Center-61,Center+38,122,22),11))using(var b=new SolidBrush(track))g.FillPath(b,pill);
                string[] tabs={"Shift","Ctrl","Alt"};
                for(int i=0;i<3;i++){
                    var r=new RectangleF(Center-59+i*40,Center+40,39,18);
                    if((int)Mode==i){using(var p=Rounded(r,9))using(var b=new LinearGradientBrush(r,accent,accent2,45))g.FillPath(b,p);}
                    Label(g,tabs[i],fSmall,(int)Mode==i?Color.White:muted,r);
                }
            }
        }
        internal void RenderTest(string file,string[] sample,int hover){dragging=false;Theme();SetFiles(sample);hovered=hover;appear=DateTime.UtcNow.AddSeconds(-1);
            using(var bmp=new Bitmap(ClientSize.Width,ClientSize.Height))using(var g=Graphics.FromImage(bmp)){DrawWheel(g);bmp.Save(file,System.Drawing.Imaging.ImageFormat.Png);}}
        protected override void Dispose(bool disposing){if(disposing&&animate!=null){animate.Stop();animate.Dispose();pageTimer.Dispose();if(fileIcon!=null){fileIcon.Dispose();fileIcon=null;}}base.Dispose(disposing);}
        internal bool ContainsPoint(Point p){float x=(p.X-Left)/scale-Center,y=(p.Y-Top)/scale-Center;return x*x+y*y<(Outer+Rim)*(Outer+Rim);}
    }


    internal sealed class HotKeyWindow : NativeWindow,IDisposable
    {
        readonly Action action;
        bool registered; internal string Shortcut {get;private set;}
        internal HotKeyWindow(Action a)
        {
            action=a;CreateHandle(new CreateParams());
            registered=Native.RegisterHotKey(Handle,1,1|2|0x4000,0x20); Shortcut="Ctrl+Alt+Space"; if(!registered){registered=Native.RegisterHotKey(Handle,1,1|2|0x4000,0x52); Shortcut="Ctrl+Alt+R";} if(!registered)Shortcut="";
        }
        internal bool Registered {get{return registered;}}
        protected override void WndProc(ref Message m){if(m.Msg==0x0312 && (int)m.WParam==1)action();else base.WndProc(ref m);}
        public void Dispose(){if(registered)Native.UnregisterHotKey(Handle,1);DestroyHandle();}
    }

    internal sealed class RondoContext : ApplicationContext
    {
        readonly NotifyIcon tray;
        readonly System.Windows.Forms.Timer closeTimer;
        readonly RadialWheel wheel;
        readonly HotKeyWindow key;
        readonly Control dispatch;
        readonly GestureInput input;
        readonly ToolStripMenuItem pause;
        MainForm fallback;
        Form settings;
        WinQueueManager durable;
        WinQueueForm queueWindow;
        string queueError;
        bool paused,cancelled;
        int running;
        readonly string preference=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),"Rondo","windows-theme.txt");
        internal RondoContext(string[] args)
        {
            wheel=new RadialWheel(Execute);
            try{if(File.Exists(preference)){int value;if(Int32.TryParse(File.ReadAllText(preference),out value)&&value>=0&&value<=2)wheel.ThemeChoice=value;}}catch{}
            var menu=new ContextMenuStrip();
            menu.Items.Add("Меню для буфера обмена",null,(s,e)=>ClipboardWheel());
            menu.Items.Add("Настройки…",null,(s,e)=>Settings());
            menu.Items.Add("Выбрать файлы…",null,(s,e)=>Pick());
            menu.Items.Add("Очередь и папки…",null,(s,e)=>ShowQueue());
            menu.Items.Add("Обычное окно",null,(s,e)=>Fallback());
            menu.Items.Add("Как пользоваться",null,(s,e)=>Help());
            menu.Items.Add("Движки и форматы…",null,(s,e)=>ShowEngines());
            pause=new ToolStripMenuItem("Приостановить жесты"){CheckOnClick=true};
            pause.CheckedChanged+=(s,e)=>{paused=pause.Checked;if(paused&&wheel.Visible&&wheel.Dragging)wheel.Dismiss();};
            menu.Items.Add(pause);menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Выход",null,(s,e)=>Quit());
            tray=new NotifyIcon{Icon=AppIcon.Value,Text="Rondo — круговое меню",Visible=true,ContextMenuStrip=menu};
            tray.DoubleClick+=(s,e)=>Settings();
            key=new HotKeyWindow(Selected);
            dispatch=new Control();var handle=dispatch.Handle;
            try{
                durable=new WinQueueManager(WinQueueManager.DefaultDirectory);
                durable.Changed+=()=>QueueUI(()=>{if(queueWindow!=null&&!queueWindow.IsDisposed&&queueWindow.Visible)queueWindow.RefreshState();});
                durable.Error+=message=>QueueUI(()=>{queueError=message;tray.ShowBalloonTip(4000,"Rondo",message,ToolTipIcon.Warning);});
                durable.Completed+=job=>QueueUI(()=>{
                    if(job.Phase==WinJobPhase.Succeeded&&job.WatchKey==null){
                        var f=WinQueueManager.Find(job.Operation);if(f!=null)wheel.Last=new WheelCommand(f.Command,f.Title,f.Detail,"\uE8A5",f);
                        tray.ShowBalloonTip(3500,"Rondo · готово",Path.GetFileName(job.Output),ToolTipIcon.Info);
                    }else if(job.Phase==WinJobPhase.Failed)tray.ShowBalloonTip(4000,"Rondo · ошибка",Path.GetFileName(job.Source)+": "+job.Note,ToolTipIcon.Warning);
                });
                durable.Start();
            }catch(Exception ex){queueError=ex.Message;}
            closeTimer=new System.Windows.Forms.Timer{Interval=500};closeTimer.Tick+=(s,e)=>{closeTimer.Stop();if(wheel.Visible&&wheel.Dragging&&!wheel.Finalizing)wheel.Dismiss();};
            input=new GestureInput(dispatch);
            input.Tapped+=(mode,point)=>{
                if(paused||cancelled)return;
                closeTimer.Stop();
                if(wheel.Visible&&wheel.Dragging){if(wheel.Mode==mode)wheel.ToggleRepeat();else wheel.SwitchTo(mode);}
                else wheel.ShowAt(point,null,true,mode);
            };
            input.Scrolled+=delta=>{if(wheel.Visible&&wheel.Dragging)wheel.PageBy(delta<0?1:-1);};
            input.Released+=()=>{if(wheel.Visible&&wheel.Dragging){closeTimer.Stop();closeTimer.Start();}cancelled=false;};
            input.Escaped+=()=>{if(wheel.Visible){wheel.Dismiss();cancelled=true;}};
            input.Pressed+=point=>{cancelled=false;if(wheel.Visible&&!wheel.Dragging&&!wheel.ContainsPoint(point))wheel.Dismiss();};
            if(args.Length>0){string[] files=args.Where(File.Exists).ToArray();if(files.Length>0)wheel.ShowAt(Cursor.Position,files,false);else if(args.Contains("--settings"))Settings();}
            else tray.ShowBalloonTip(3500,"Rondo",input.Running?"Перетащите файл и кратко нажмите Shift. Ctrl — инструменты, Alt — действия.":"Глобальные жесты недоступны; используйте горячую клавишу или меню в трее.",ToolTipIcon.Info);
        }
        void Help(){MessageBox.Show("Начните перетаскивать файл, кратко нажмите и отпустите Shift — круг конвертаций появляется у курсора.\nCtrl — инструменты, Alt — действия. Повторный тап того же модификатора показывает последнее действие.\n\nОтпустите файл над сектором. "+(key.Registered?key.Shortcut:"Меню в трее")+" открывает меню выбранных файлов. Tab переключает кольца, стрелки и Enter выбирают сектор. Esc отменяет. Если секторов много, колесо мыши или сектор «Ещё» переключает страницу.\nИсходники не перезаписываются. Результаты рядом с ними.","Rondo",MessageBoxButtons.OK,MessageBoxIcon.Information);}
        void ShowEngines(){
            string guide=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"Engine-Setup.html");
            string status=String.Join("\n",new[]{"Blood: "+(Core.BloodAvailable?"доступен":"недоступен"),"FFmpeg: "+(Engines.Ffmpeg!=null?"найден":"не найден"),"Pandoc: "+(Engines.Pandoc!=null?"найден":"не найден"),"7-Zip: "+(Engines.SevenZip!=null?"найден":"не найден"),"Poppler: "+(Engines.PdfToPpm!=null&&Engines.PdfToText!=null?"найден":"не найден"),"qpdf: "+(Engines.Qpdf!=null?"найден":"не найден"),"LibreOffice: "+(Engines.Office!=null?"найден":"не найден"),"Доступные одиночные операции: "+Core.AllFormats.Length});
            bool available=File.Exists(guide);
            var choice=MessageBox.Show(status+(available?"\n\nОткрыть инструкцию по подключению?":"\n\nИнструкция: Windows/README.md в репозитории Rondo."),"Rondo · движки",available?MessageBoxButtons.YesNo:MessageBoxButtons.OK,MessageBoxIcon.Information);
            if(available&&choice==DialogResult.Yes)try{System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(guide){UseShellExecute=true});}catch(Exception e){MessageBox.Show(e.Message,"Rondo",MessageBoxButtons.OK,MessageBoxIcon.Warning);}
        }
        void Selected()
        {
            if(paused)return;
            var files=Native.ExplorerSelection(Native.GetForegroundWindow());
            if(files.Length==0){try{if(Clipboard.ContainsFileDropList())files=Clipboard.GetFileDropList().Cast<string>().Where(File.Exists).ToArray();}catch{}}
            if(files.Length==0){tray.ShowBalloonTip(3500,"Rondo","Выберите файл в Проводнике или скопируйте его (Ctrl+C).",ToolTipIcon.Info);return;}
            wheel.ShowAt(Cursor.Position,files,false);
        }
        void ClipboardWheel()
        {
            string[] files=new string[0];try{if(Clipboard.ContainsFileDropList())files=Clipboard.GetFileDropList().Cast<string>().Where(File.Exists).ToArray();}catch{}
            if(files.Length==0){tray.ShowBalloonTip(3000,"Rondo","В буфере обмена нет файлов.",ToolTipIcon.Info);return;}
            wheel.ShowAt(Cursor.Position,files,false);
        }
        void Pick()
        {
            using(var dlg=new OpenFileDialog{Multiselect=true,Filter="Все файлы|*.*"})
                if(dlg.ShowDialog()==DialogResult.OK)wheel.ShowAt(Cursor.Position,dlg.FileNames,false);
        }
        void Settings()
        {
            if(settings!=null&&!settings.IsDisposed){settings.Show();settings.Activate();return;}
            settings=new Form{Text="Rondo — настройки",Width=540,Height=380,MinimumSize=new Size(500,350),StartPosition=FormStartPosition.CenterScreen,Font=new Font("Segoe UI",10F)};
            var p=new TableLayoutPanel{Dock=DockStyle.Fill,Padding=new Padding(28),ColumnCount=1,RowCount=7};settings.Controls.Add(p);
            foreach(var h in new[]{46,46,37,42,38,40,40})p.RowStyles.Add(new RowStyle(SizeType.Absolute,h));
            p.Controls.Add(new Label{Text="Rondo",Font=new Font("Segoe UI",24,FontStyle.Bold),Dock=DockStyle.Fill},0,0);
            p.Controls.Add(new Label{Text="Круговое меню · Windows preview\nПеретащите файл и нажмите модификатор.",Dock=DockStyle.Fill},0,1);
            p.Controls.Add(new Label{Text="Shift — конвертация  ·  Ctrl — инструменты  ·  Alt — действия",Dock=DockStyle.Fill},0,2);
            var theme=new ComboBox{DropDownStyle=ComboBoxStyle.DropDownList,Width=260};theme.Items.AddRange(new[]{"Оформление: как в системе","Оформление: тёмное","Оформление: светлое"});theme.SelectedIndex=wheel.ThemeChoice;
            theme.SelectedIndexChanged+=(s,e)=>{wheel.ThemeChoice=theme.SelectedIndex;try{Directory.CreateDirectory(Path.GetDirectoryName(preference));File.WriteAllText(preference,wheel.ThemeChoice.ToString());}catch{}};
            p.Controls.Add(theme,0,3);
            var box=new CheckBox{Text="Приостановить жесты",Checked=paused,Dock=DockStyle.Fill};box.CheckedChanged+=(s,e)=>pause.Checked=box.Checked;p.Controls.Add(box,0,4);
            p.Controls.Add(new Label{Text=key.Registered?key.Shortcut+" — меню выбранных файлов":"Горячая клавиша занята. Используйте меню в трее.",Dock=DockStyle.Fill},0,5);
            var buttons=new FlowLayoutPanel{Dock=DockStyle.Fill};var pick=new Button{Text="Выбрать файлы…",AutoSize=true};pick.Click+=(s,e)=>{settings.Hide();Pick();};var form=new Button{Text="Обычное окно",AutoSize=true};form.Click+=(s,e)=>Fallback();buttons.Controls.AddRange(new Control[]{pick,form});p.Controls.Add(buttons,0,6);
            settings.Show();settings.Activate();
        }
        void QueueUI(Action action){try{if(dispatch.IsHandleCreated&&!dispatch.IsDisposed)dispatch.BeginInvoke(action);}catch(InvalidOperationException){}}
        void ShowQueue(){
            if(durable==null){MessageBox.Show(queueError??"Очередь недоступна. Закройте другую копию Rondo.","Rondo",MessageBoxButtons.OK,MessageBoxIcon.Warning);return;}
            if(queueWindow==null||queueWindow.IsDisposed)queueWindow=new WinQueueForm(durable);
            queueWindow.RefreshState();queueWindow.Show();queueWindow.Activate();
        }
        void NoteOutput(string p){try{if(durable!=null)durable.NoteOutput(p);}catch(Exception ex){queueError=ex.Message;}}
        void Fallback()
        {
            if(fallback==null||fallback.IsDisposed)fallback=new MainForm(durable,ShowQueue);
            fallback.Show();fallback.Activate();
        }
        internal static string Hash(string path)
        {
            using(var stream=File.OpenRead(path))using(var sha=System.Security.Cryptography.SHA256.Create())return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-","").ToLowerInvariant();
        }
        internal static bool ValidUtf8(string path)
        {
            var info=new FileInfo(path);
            if(info.Length>32L*1024*1024)throw new IOException("Ограничение проверки: 32 МБ");
            var bytes=File.ReadAllBytes(path);
            try{new UTF8Encoding(false,true).GetString(bytes);return true;}catch(DecoderFallbackException){return false;}
        }
        async void Execute(string[] files,WheelCommand op)
        {
            if(op.Conversion!=null){await ConvertFiles(files,op);return;}
            running++;
            try{
                if(BatchTools.IsBatch(op.Id)){var output=await BatchTools.Execute(files,op.Id);NoteOutput(output);tray.ShowBalloonTip(4000,"Rondo",Path.GetFileName(output),ToolTipIcon.Info);} else if(op.Id=="path"){Clipboard.SetText(String.Join(Environment.NewLine,files));tray.ShowBalloonTip(3000,"Rondo","Путь скопирован.",ToolTipIcon.Info);}
                else if(op.Id=="folder"){
                    foreach(var folder in files.Select(Path.GetDirectoryName).Distinct(StringComparer.OrdinalIgnoreCase)){
                        if(Directory.Exists(folder))System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe","\""+folder+"\""){UseShellExecute=false});
                    }
                }else if(op.Id=="sha256"){
                    var result=await Task.Run(()=>String.Join(Environment.NewLine,files.Select(p=>Hash(p)+"  "+Path.GetFileName(p))));
                    Clipboard.SetText(result);MessageBox.Show(result+"\n\nСкопировано в буфер обмена.","Rondo — SHA-256");
                }else if(op.Id=="utf8"){
                    var result=await Task.Run(()=>String.Join(Environment.NewLine,files.Select(p=>Path.GetFileName(p)+": "+(ValidUtf8(p)?"валидный UTF-8":"не UTF-8"))));
                    MessageBox.Show(result,"Rondo — проверка UTF-8");
                }else if(op.Id=="details"){
                    var result=String.Join(Environment.NewLine,files.Select(p=>Path.GetFileName(p)+" · "+new FileInfo(p).Length+" Б"));
                    MessageBox.Show(result,"Rondo — сведения");
                }else return;
                wheel.Last=op;
            }catch(Exception ex){MessageBox.Show(ex.Message,"Rondo",MessageBoxButtons.OK,MessageBoxIcon.Warning);}finally{running--;}
        }
        async Task ConvertFiles(string[] files,WheelCommand op)
        {
            if(WinQueueManager.Eligible(op.Conversion)){
                try{
                    if(durable==null)throw new IOException(queueError??"Очередь недоступна. Закройте другую копию Rondo.");
                    var added=durable.Submit(files,op.Conversion,null);
                    tray.ShowBalloonTip(2500,"Rondo · очередь","Добавлено: "+added.Count+(added.Count<files.Length?" · Пропущено: "+(files.Length-added.Count):""),ToolTipIcon.Info);
                }catch(Exception e){MessageBox.Show(e.Message,"Rondo",MessageBoxButtons.OK,MessageBoxIcon.Warning);}
                return;
            }
            running++;int ok=0;var messages=new List<string>();
            try{
                foreach(var path in files){
                    try{var output=await Core.ConvertAsync(path,op.Conversion,null);ok++;messages.Add(output);NoteOutput(output);}
                    catch(Exception ex){messages.Add(Path.GetFileName(path)+": "+ex.Message);}
                }
                if(ok==files.Length){wheel.Last=op;tray.ShowBalloonTip(4000,"Rondo · готово",files.Length==1?Path.GetFileName(messages[0]):ok+" файлов",ToolTipIcon.Info);}
                else MessageBox.Show(String.Format("Конвертировано: {0}/{1}\n\n{2}",ok,files.Length,String.Join("\n",messages)),"Rondo",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            }finally{running--;}
        }
        void Quit(){if(running>0){tray.ShowBalloonTip(2500,"Rondo","Дождитесь завершения конвертации.",ToolTipIcon.Info);return;}ExitThread();}
        protected override void ExitThreadCore()
        {
            if(durable!=null)durable.Dispose();
            if(queueWindow!=null&&!queueWindow.IsDisposed)queueWindow.Dispose();
            input.Dispose();closeTimer.Stop();closeTimer.Dispose();key.Dispose();wheel.Dispose();dispatch.Dispose();
            if(settings!=null&&!settings.IsDisposed)settings.Dispose();
            if(fallback!=null&&!fallback.IsDisposed)fallback.Dispose();
            tray.Visible=false;tray.Dispose();base.ExitThreadCore();
        }
    }
}
