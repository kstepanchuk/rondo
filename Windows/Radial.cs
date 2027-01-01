using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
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

    internal sealed class RadialWheel : Form
    {
        internal readonly Action<string[],Conversion> Chosen;
        string[] paths=new string[0];
        Conversion[] operations=new Conversion[0];
        int hovered=-1;
        bool dragging;
        bool finalizing;
        bool dark;
        const float Wheel=380, WidthD=380, HeightD=426, Center=190, Inner=58, Outer=176;
        float scale=1;
        internal bool Dragging {get{return dragging;}}
        internal bool Finalizing {get{return finalizing;}}
        internal RadialWheel(Action<string[],Conversion> chosen)
        {
            Chosen=chosen; Text="Rondo - Radial";
            FormBorderStyle=FormBorderStyle.None; ShowInTaskbar=false; TopMost=true;
            StartPosition=FormStartPosition.Manual; AutoScaleMode=AutoScaleMode.None;
            DoubleBuffered=true; KeyPreview=true; AllowDrop=true;
            using(var g=Graphics.FromHwnd(IntPtr.Zero))scale=Math.Max(0.8f,Math.Min(2f,g.DpiX/96f));
            ClientSize=new Size((int)(WidthD*scale),(int)(HeightD*scale));
            // Hit-test only the round wheel and the card; no invisible rectangular overlay.
            using(var p=new GraphicsPath()){
                p.AddEllipse(5*scale,5*scale,370*scale,370*scale);
                using(var card=Rounded(new RectangleF(18*scale,388*scale,344*scale,30*scale),15*scale))p.AddPath(card,false);
                Region=new Region(p);
            }
            try { using(var k=Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))dark=k!=null && (int)k.GetValue("AppsUseLightTheme",1)==0; }catch{}
            DragEnter+=OnDrag; DragOver+=OnDrag;
            DragLeave+=(s,e)=>SetHover(-1);
            DragDrop+=OnDrop;
            MouseMove+=(s,e)=>{if(!dragging)SetHover(IndexAt(e.Location));};
            MouseLeave+=(s,e)=>{if(!dragging)SetHover(-1);};
            MouseDown+=(s,e)=>{if(!dragging){int i=IndexAt(e.Location);if(e.Button==MouseButtons.Left&&i>=0)Choose(i,paths);else Dismiss();}};
            Deactivate+=(s,e)=>{if(!dragging&&!finalizing)Dismiss();};
            KeyDown+=(s,e)=>{
                if(e.KeyCode==Keys.Escape){Dismiss();e.Handled=true;}
                else if(!dragging && (e.KeyCode==Keys.Left||e.KeyCode==Keys.Down||e.KeyCode==Keys.Right||e.KeyCode==Keys.Up) && operations.Length>0) {
                    int delta=(e.KeyCode==Keys.Left||e.KeyCode==Keys.Down)?-1:1;
                    SetHover((hovered+delta+operations.Length)%operations.Length);e.Handled=true;
                }else if(!dragging && e.KeyCode==Keys.Enter&&hovered>=0){Choose(hovered,paths);e.Handled=true;}
            };
        }
        protected override bool ShowWithoutActivation {get{return dragging;}}
        protected override CreateParams CreateParams {
            get {
                var cp=base.CreateParams;
                cp.ExStyle|=0x80; // tool window
                if(dragging)cp.ExStyle|=0x08000000; // WS_EX_NOACTIVATE, only during drag
                return cp;
            }
        }
        protected override void WndProc(ref Message m)
        {
            if(dragging && m.Msg==0x21){m.Result=(IntPtr)3;return;} // MA_NOACTIVATE
            base.WndProc(ref m);
        }
        internal static Conversion[] ForFiles(string[] files)
        {
            if(files==null || files.Length==0)return Core.Formats.ToArray();
            return Core.Formats.Where(f=>files.All(p=>Core.Matches(p,f))).ToArray();
        }
        internal void ShowAt(Point pointer,string[] files,bool forDrag)
        {
            if(Visible)Dismiss();
            if(dragging!=forDrag){dragging=forDrag;if(IsHandleCreated)RecreateHandle();}
            finalizing=false;
            SetFiles(files??new string[0]);
            var bounds=Screen.FromPoint(pointer).WorkingArea;
            Location=new Point(Math.Max(bounds.Left,Math.Min(pointer.X-(int)(Center*scale),bounds.Right-Width)),
                               Math.Max(bounds.Top,Math.Min(pointer.Y-(int)(Center*scale),bounds.Bottom-Height)));
            Show();
            if(!dragging)Activate();
        }
        internal void Dismiss()
        {
            if(Visible)Hide();hovered=-1;paths=new string[0];operations=new Conversion[0];finalizing=false;
        }
        void SetFiles(string[] files)
        {
            paths=files;
            operations=ForFiles(files);
            hovered=-1;Invalidate();
        }
        internal static int SectorIndex(float x,float y,int count)
        {
            double dx=x-Center,dy=y-Center,r=Math.Sqrt(dx*dx+dy*dy);
            if(count==0||r<=Inner||r>=Outer+7)return -1;
            double theta=(Math.Atan2(dy,dx)*180.0/Math.PI+90+360)%360;
            return Math.Min(count-1,(int)(theta/(360.0/count)));
        }
        int IndexAt(Point p){return SectorIndex(p.X/scale,p.Y/scale,operations.Length);}
        void SetHover(int index){if(index==hovered)return;hovered=index;Invalidate();}
        static string[] Payload(IDataObject data)
        {
            try {
                if(data!=null && data.GetDataPresent(DataFormats.FileDrop,false))
                    return ((string[])data.GetData(DataFormats.FileDrop,false)??new string[0]).Where(p=>!String.IsNullOrWhiteSpace(p)).ToArray();
            } catch { }
            return new string[0];
        }
        void OnDrag(object sender,DragEventArgs e)
        {
            if(!dragging||finalizing){e.Effect=DragDropEffects.None;return;}
            var files=Payload(e.Data);
            if(files.Length==0){SetHover(-1);e.Effect=DragDropEffects.None;return;}
            if(!files.SequenceEqual(paths,StringComparer.OrdinalIgnoreCase))SetFiles(files);
            int i=IndexAt(PointToClient(new Point(e.X,e.Y)));
            SetHover(i);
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
            if(i<0){Dismiss();return;}
            e.Effect=DragDropEffects.Copy;
            var conversion=operations[i];
            finalizing=true;
            // Hide and run after OLE completes the drop, ensuring Explorer sees COPY.
            BeginInvoke((Action)(()=>{Dismiss();Chosen(actual,conversion);}));
        }
        void Choose(int index,string[] files)
        {
            if(index<0||index>=operations.Length||files.Length==0){Dismiss();return;}
            var format=operations[index];var copy=files.ToArray();Dismiss();Chosen(copy,format);
        }
        static GraphicsPath Rounded(RectangleF r,float radius)
        {
            float d=radius*2;var p=new GraphicsPath();
            p.AddArc(r.X,r.Y,d,d,180,90);p.AddArc(r.Right-d,r.Y,d,d,270,90);
            p.AddArc(r.Right-d,r.Bottom-d,d,d,0,90);p.AddArc(r.X,r.Bottom-d,d,d,90,90);p.CloseFigure();return p;
        }
        static GraphicsPath Sector(float outer,float inner,float start,float sweep)
        {
            var p=new GraphicsPath();
            p.AddArc(Center-outer,Center-outer,2*outer,2*outer,start,sweep);
            p.AddArc(Center-inner,Center-inner,2*inner,2*inner,start+sweep,-sweep);p.CloseFigure();return p;
        }
        static void Label(Graphics g,string value,Font font,Color color,RectangleF bounds)
        {
            using(var b=new SolidBrush(color))using(var sf=new StringFormat{Alignment=StringAlignment.Center,LineAlignment=StringAlignment.Center,Trimming=StringTrimming.EllipsisCharacter,FormatFlags=StringFormatFlags.NoWrap})g.DrawString(value,font,b,bounds,sf);
        }
        protected override void OnPaint(PaintEventArgs e){DrawWheel(e.Graphics);}
        internal void DrawWheel(Graphics g)
        {
            g.SmoothingMode=SmoothingMode.AntiAlias;g.TextRenderingHint=System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            g.ScaleTransform(scale,scale);
            Color background=dark?Color.FromArgb(15,15,18):Color.FromArgb(252,252,253);
            Color sector=dark?Color.FromArgb(33,31,33):Color.FromArgb(237,242,252);
            Color accent=dark?Color.FromArgb(230,41,48):Color.FromArgb(33,120,242);
            Color text=dark?Color.White:Color.FromArgb(26,26,26);
            Color muted=dark?Color.FromArgb(181,181,185):Color.FromArgb(115,120,130);
            Color border=dark?Color.FromArgb(66,63,66):Color.FromArgb(213,226,250);
            g.Clear(background);
            using(var b=new SolidBrush(background))g.FillEllipse(b,6,6,368,368);
            using(var p=new Pen(border))g.DrawEllipse(p,7,7,366,366);
            using(var fBig=new Font("Segoe UI",15,FontStyle.Bold,GraphicsUnit.Pixel))
            using(var fTitle=new Font("Segoe UI",12,FontStyle.Bold,GraphicsUnit.Pixel))
            using(var fSmall=new Font("Segoe UI",11,FontStyle.Regular,GraphicsUnit.Pixel))
            using(var fCenter=new Font("Segoe UI",22,FontStyle.Bold,GraphicsUnit.Pixel)){
                float step=360f/Math.Max(1,operations.Length);
                for(int i=0;i<operations.Length;i++){
                    bool hover=i==hovered;
                    float r=hover?Outer+7:Outer;
                    float gap=operations.Length>1?1.5f:0;
                    using(var s=Sector(r,Inner+6,-90+i*step+gap,step-gap*2))
                    using(var b=new SolidBrush(hover?accent:sector))g.FillPath(b,s);
                    var fmt=operations[i];double a=(-90+(i+0.5)*step)*Math.PI/180;
                    float labelR=(Outer+Inner+6)/2+(hover?4:0);
                    var c=new PointF(Center+(float)Math.Cos(a)*labelR,Center+(float)Math.Sin(a)*labelR);
                    Label(g,fmt.Target.ToUpperInvariant(),fBig,hover?Color.White:text,new RectangleF(c.X-50,c.Y-18,100,21));
                    Label(g,fmt.Source.ToUpperInvariant()+" → "+fmt.Target.ToUpperInvariant(),fSmall,hover?Color.White:muted,new RectangleF(c.X-55,c.Y+3,110,18));
                }
                using(var b=new SolidBrush(sector))g.FillEllipse(b,Center-Inner,Center-Inner,Inner*2,Inner*2);
                using(var p=new Pen(border))g.DrawEllipse(p,Center-Inner,Center-Inner,Inner*2,Inner*2);
                string centerTitle=hovered>=0?operations[hovered].Target.ToUpperInvariant():"⇧";
                string centerSub=hovered>=0?(dragging?"Отпустите файл":"Конвертировать"):(operations.Length==0?"Нет общего формата":(dragging?"Конвертация":"Выберите формат"));
                Label(g,centerTitle,fCenter,accent,new RectangleF(Center-55,Center-30,110,35));
                Label(g,centerSub,fSmall,muted,new RectangleF(Center-55,Center+7,110,21));
                string card=paths.Length==0?"Перетащите файл на сектор":(paths.Length==1?Path.GetFileName(paths[0]):paths.Length+" файлов");
                if(hovered>=0 && paths.Length==1)card+="  →  "+Path.GetFileNameWithoutExtension(paths[0])+"."+operations[hovered].Target;
                else if(hovered>=0 && paths.Length>1)card+="  →  "+operations[hovered].Target.ToUpperInvariant();
                using(var p=Rounded(new RectangleF(18,388,344,30),15)){
                    using(var b=new SolidBrush(background))g.FillPath(b,p);
                    using(var pen=new Pen(border))g.DrawPath(pen,p);
                }
                Label(g,card,fSmall,text,new RectangleF(28,391,324,24));
            }
        }
        internal void RenderTest(string file,string[] sample,int hover)
        {
            dragging=false;SetFiles(sample);hovered=hover;
            using(var bmp=new Bitmap(ClientSize.Width,ClientSize.Height))
            using(var g=Graphics.FromImage(bmp)){DrawWheel(g);bmp.Save(file,System.Drawing.Imaging.ImageFormat.Png);}
        }
    }

    internal sealed class HotKeyWindow : NativeWindow,IDisposable
    {
        readonly Action action;
        bool registered;
        internal HotKeyWindow(Action a)
        {
            action=a;CreateHandle(new CreateParams());
            registered=Native.RegisterHotKey(Handle,1,1|2|0x4000,0x20); // Ctrl+Alt+Space
        }
        internal bool Registered {get{return registered;}}
        protected override void WndProc(ref Message m){if(m.Msg==0x0312 && (int)m.WParam==1)action();else base.WndProc(ref m);}
        public void Dispose(){if(registered)Native.UnregisterHotKey(Handle,1);DestroyHandle();}
    }

    internal sealed class RondoContext : ApplicationContext
    {
        readonly NotifyIcon tray;
        readonly Timer timer;
        readonly RadialWheel wheel;
        readonly HotKeyWindow key;
        MainForm fallback;
        bool previousLeft,dragCandidate,shownDuringPress,cancelled;
        Point press;
        DateTime release=DateTime.MinValue;
        int running;


        internal RondoContext(string[] args)
        {
            wheel=new RadialWheel(ConvertFiles);
            var menu=new ContextMenuStrip();
            menu.Items.Add("Выбрать файлы…",null,(s,e)=>Pick());
            menu.Items.Add("Обычное окно",null,(s,e)=>Fallback());
            menu.Items.Add("Как пользоваться",null,(s,e)=>Help());
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Выход",null,(s,e)=>Quit());
            tray=new NotifyIcon{Icon=SystemIcons.Application,Text="Rondo — круговое меню",Visible=true,ContextMenuStrip=menu};
            tray.DoubleClick+=(s,e)=>Pick();
            key=new HotKeyWindow(Selected);
            timer=new Timer{Interval=30};
            timer.Tick+=Tick;timer.Start();
            if(args.Length>0){
                string[] files=args.Where(File.Exists).ToArray();
                if(files.Length>0)wheel.ShowAt(Cursor.Position,files,false);
            } else tray.ShowBalloonTip(3500,"Rondo","Перетаскивайте файл из Проводника и удерживайте Shift. "+(key.Registered?"Ctrl+Alt+Space — меню выбранных файлов.":"Дважды нажмите значок Rondo, чтобы выбрать файл."),ToolTipIcon.Info);
        }
        void Help(){MessageBox.Show("1. Перетащите файл в Проводнике и удерживайте Shift.\n2. В появившемся круге перетащите файл на нужный формат.\n3. Результат сохранится рядом с исходником.\n\nCtrl+Alt+Space — меню для выделенных файлов.\nEsc или щелчок вне меню — отмена. Если круг не появился, дважды нажмите значок Rondo в трее.","Rondo",MessageBoxButtons.OK,MessageBoxIcon.Information);}
        void Tick(object sender,EventArgs e)
        {
            bool left=Native.Down(1),shift=Native.Down(0x10),esc=Native.Down(0x1B);
            Point now=Cursor.Position;
            if(left&&!previousLeft){press=now;dragCandidate=Native.ExplorerWindow(Native.GetForegroundWindow());shownDuringPress=false;cancelled=false;release=DateTime.MinValue;}
            if(esc && wheel.Visible){wheel.Dismiss();cancelled=true;shownDuringPress=true;}
            if(left&&dragCandidate&&!cancelled&&!shownDuringPress&&shift&&!wheel.Visible){
                if(Math.Abs(now.X-press.X)>=SystemInformation.DragSize.Width/2+2||Math.Abs(now.Y-press.Y)>=SystemInformation.DragSize.Height/2+2){
                    wheel.ShowAt(now,null,true);shownDuringPress=true;
                }
            }
            if(!left && previousLeft)release=DateTime.UtcNow;
            if(!left&&wheel.Visible&&wheel.Dragging&&!wheel.Finalizing&&release!=DateTime.MinValue&&(DateTime.UtcNow-release).TotalMilliseconds>250)wheel.Dismiss();
            previousLeft=left;
        }
        void Selected()
        {
            var files=Native.ExplorerSelection(Native.GetForegroundWindow());
            if(files.Length==0){Pick();return;}
            wheel.ShowAt(Cursor.Position,files,false);
        }
        void Pick()
        {
            using(var dlg=new OpenFileDialog{Multiselect=true,Filter="Поддерживаемые файлы|*.srt;*.vtt;*.csv;*.json;*.yaml;*.yml|Все файлы|*.*"})
                if(dlg.ShowDialog()==DialogResult.OK)wheel.ShowAt(Cursor.Position,dlg.FileNames,false);
        }
        void Fallback()
        {
            if(fallback==null||fallback.IsDisposed)fallback=new MainForm();
            fallback.Show();fallback.Activate();
        }
        async void ConvertFiles(string[] files,Conversion conversion)
        {
            running++;int ok=0;var messages=new List<string>();
            try{
                foreach(var path in files){
                    try{var output=await Core.ConvertAsync(path,conversion,null);ok++;messages.Add(output);}
                    catch(Exception ex){messages.Add(Path.GetFileName(path)+": "+ex.Message);}
                }
                if(ok==files.Length)tray.ShowBalloonTip(4000,"Rondo · готово",files.Length==1?Path.GetFileName(messages[0]):ok+" файлов",ToolTipIcon.Info);
                else MessageBox.Show(String.Format("Конвертировано: {0}/{1}\n\n{2}",ok,files.Length,String.Join("\n",messages)),"Rondo",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            }finally{running--;}
        }
        void Quit(){if(running>0){tray.ShowBalloonTip(2500,"Rondo","Дождитесь завершения конвертации.",ToolTipIcon.Info);return;}ExitThread();}
        protected override void ExitThreadCore()
        {
            timer.Stop();timer.Dispose();key.Dispose();wheel.Dispose();
            if(fallback!=null&&!fallback.IsDisposed)fallback.Dispose();
            tray.Visible=false;tray.Dispose();base.ExitThreadCore();
        }
    }
}

