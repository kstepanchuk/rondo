using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Rondo.Windows
{
    internal sealed class Conversion
    {
        public readonly string Source, Target, Command, Title, Group, Suffix, Detail; public readonly Func<string,string,Task> Handler; public readonly WheelMode Mode;
        public Conversion(string source, string target)
        { Source = source; Target = target; Command = source + "-to-" + target; Title=target.ToUpperInvariant();Group=source;Suffix="";Detail=source.ToUpperInvariant()+" → "+Title;Mode=WheelMode.Convert; }
        public Conversion(string source,string target,string id,string title,string group,Func<string,string,Task> handler,WheelMode mode,string suffix,string detail)
        {Source=source;Target=target;Command=id;Title=title;Group=group;Handler=handler;Mode=mode;Suffix=suffix;Detail=detail??(source=="VIDEO"?"Видео":source=="MEDIA"?"Медиа":source=="IMAGE"?"Изображение":source=="DOC"?"Документ":source=="PDF"?"Документ":source=="AUDIO"?"Аудио":source=="HDR"?"BT.709":source=="OFFICE"?"Документ":"Файл");}
        public override string ToString() { return Handler==null?Source.ToUpperInvariant()+" → "+Title:Title+" · "+Detail; }
    }

    internal static class Core
    {
        internal static readonly Conversion[] Formats = {
            new Conversion("srt","vtt"), new Conversion("vtt","srt"),
            new Conversion("csv","json"), new Conversion("json","csv"),
            new Conversion("yaml","json"), new Conversion("json","yaml"),
            new Conversion("csv","yaml"), new Conversion("yaml","csv")
        };
        static readonly object bloodLock=new object();
        static string bloodSignature;
        static bool bloodReady;
        static DateTime bloodChecked;
        internal static bool BloodAvailable
        {
            get {
                lock(bloodLock){
                    string root=AppDomain.CurrentDomain.BaseDirectory;
                    var paths=new[]{Path.Combine(root,"rondo-blood-core.exe"),Path.Combine(root,"vcruntime140.dll"),Path.Combine(Environment.SystemDirectory,"vcruntime140.dll")};
                    string signature=String.Join("|",paths.Select(p=>{
                        try{var f=new FileInfo(p);return f.Exists?f.Length+":"+f.LastWriteTimeUtc.Ticks:"missing";}
                        catch(IOException){return "missing";}catch(UnauthorizedAccessException){return "missing";}
                    }));
                    if(signature!=bloodSignature||(!bloodReady&&(DateTime.UtcNow-bloodChecked).TotalSeconds>=10)){
                        bloodReady=DetectBlood();bloodSignature=signature;bloodChecked=DateTime.UtcNow;
                    }
                    return bloodReady;
                }
            }
        }
        static bool DetectBlood()
        {
            string root=AppDomain.CurrentDomain.BaseDirectory, exe=Path.Combine(root,"rondo-blood-core.exe");
            if(!File.Exists(exe))return false;
            if(!File.Exists(Path.Combine(root,"vcruntime140.dll"))&&!File.Exists(Path.Combine(Environment.SystemDirectory,"vcruntime140.dll")))return false;
            try{return Engines.Run(exe,new[]{"--version"},5).GetAwaiter().GetResult().Contains("rondo-blood-core");}
            catch{return false;}
        }
        internal static Conversion[] AllFormats { get {return (BloodAvailable?Formats:new Conversion[0]).Concat(Engines.Catalog).ToArray();} }
        internal static bool Matches(string input, Conversion format)
        {
            string ext = Path.GetExtension(input).TrimStart('.').ToLowerInvariant();
            if(format.Handler!=null){
                if(format.Mode==WheelMode.Convert && ext==format.Target && !format.Command.StartsWith("ff-hap"))return false;
                return format.Group=="*" || format.Group.Split(' ').Contains(ext);
            }
            return ext == format.Source || (ext == "yml" && format.Source == "yaml") || (ext == "tsv" && format.Source == "csv");
        }
        internal static async Task<string> ConvertAsync(string input, Conversion format, string directory)
        {
            if(format.Handler!=null)return await Engines.Execute(input,format,directory);
            if(!BloodAvailable)throw new IOException("Ядро Blood недоступно. Проверьте Microsoft Visual C++ x64 в инструкции по движкам и перезапустите Rondo.");
            var file = new FileInfo(input);
            if (!file.Exists || !Matches(input, format)) throw new IOException("Неподходящий или недоступный исходный файл.");
            if (file.Length > 32L * 1024 * 1024) throw new IOException("Ограничение альфа-версии: 32 МБ на файл.");
            string engine = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "rondo-blood-core.exe");
            if (!File.Exists(engine)) throw new IOException("Не найден rondo-blood-core.exe рядом с Rondo.exe.");
            string destination = String.IsNullOrWhiteSpace(directory) ? file.DirectoryName : directory;
            string temp = Path.Combine(destination, ".rondo-" + Guid.NewGuid().ToString("N") + ".tmp");
            try
            {
                var info = new ProcessStartInfo(engine, format.Command + " \"" + file.FullName + "\"") {
                    WorkingDirectory = AppDomain.CurrentDomain.BaseDirectory,
                    UseShellExecute = false, CreateNoWindow = true,
                    RedirectStandardOutput = true, RedirectStandardError = true,
                    StandardErrorEncoding = new UTF8Encoding(false)
                };
                using (var process = Process.Start(info))
                using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    var copy = process.StandardOutput.BaseStream.CopyToAsync(stream);
                    var errors = process.StandardError.ReadToEndAsync();
                    var exited = Task.Run(() => process.WaitForExit(60000));
                    if (!await exited) { process.Kill(); await Task.WhenAll(copy, errors); throw new IOException("Превышено время конвертации (60 с)."); }
                    await Task.WhenAll(copy, errors);
                    if (process.ExitCode != 0) throw new IOException("Ошибка ядра: " + (String.IsNullOrWhiteSpace(errors.Result) ? process.ExitCode.ToString() : errors.Result.Trim()));
                }
                for (int i = 0; i < 10000; i++)
                {
                    string name = Path.GetFileNameWithoutExtension(input) + (i == 0 ? "" : " (" + i + ")") + "." + format.Target;
                    string target = Path.Combine(destination, name);
                    try { File.Move(temp, target); return target; }
                    catch (IOException) { if (!File.Exists(target) && !Directory.Exists(target)) throw; }
                }
                throw new IOException("Не удалось выбрать свободное имя.");
            }
            finally { if (File.Exists(temp)) File.Delete(temp); }
        }
    }

    internal static class AppIcon
    {
        internal static readonly Icon Value = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath) ?? SystemIcons.Application;
    }

    internal sealed class MainForm : Form
    {
        readonly ListBox files = new ListBox();
        readonly ComboBox formats = new ComboBox();
        readonly TextBox output = new TextBox(), log = new TextBox();
        readonly Button add = new Button(), remove = new Button(), browse = new Button(), run = new Button();
        readonly Label status = new Label();
        bool busy;
        readonly WinQueueManager durable;
        readonly Action showQueue;

        internal MainForm(WinQueueManager manager=null, Action openQueue=null)
        {
            durable=manager;showQueue=openQueue;
            Text = "Rondo · Blood Preview"; Icon=AppIcon.Value;
            Width = 760; Height = 620; MinimumSize = new Size(600, 510);
            StartPosition = FormStartPosition.CenterScreen;
            AutoScaleMode = AutoScaleMode.Dpi; Font = new Font("Segoe UI", 10F);
            BackColor = Color.FromArgb(245, 246, 248);
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(20), ColumnCount = 1, RowCount = 8 };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100F));
            foreach (var size in new[] { 47, 42, -55, 39, 43, 41, -45, 28 }) layout.RowStyles.Add(size < 0 ? new RowStyle(SizeType.Percent, -size) : new RowStyle(SizeType.Absolute, size));
            Controls.Add(layout);
            var title = new Label { Text = "Rondo", Font = new Font("Segoe UI", 23F, FontStyle.Bold), Dock = DockStyle.Fill, ForeColor = Color.FromArgb(27,30,38) };
            layout.Controls.Add(title, 0, 0);
            layout.Controls.Add(new Label { Text = "Перетащите файлы сюда или добавьте их вручную. Исходники сохраняются.", Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft }, 0, 1);
            files.Dock = DockStyle.Fill; files.SelectionMode = SelectionMode.MultiExtended; files.AllowDrop = true;
            files.DragEnter += (s,e) => e.Effect = !busy && e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            files.DragDrop += (s,e) => AddPaths((string[])e.Data.GetData(DataFormats.FileDrop));
            layout.Controls.Add(files,0,2);
            var controls = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false };
            add.Text = "Добавить…"; add.AutoSize = true;
            remove.Text = "Убрать"; remove.AutoSize = true;
            formats.DropDownStyle = ComboBoxStyle.DropDownList; formats.Width = 225;
            formats.Items.AddRange(Core.AllFormats.Where(f=>f.Mode==WheelMode.Convert).ToArray()); if(formats.Items.Count>0)formats.SelectedIndex = 0;
            controls.Controls.AddRange(new Control[]{ add, remove, new Label{Text="Формат",AutoSize=true,Margin=new Padding(16,7,0,0)}, formats});
            layout.Controls.Add(controls,0,3);
            var dest = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3 };
            dest.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize)); dest.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100F)); dest.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,102));
            dest.Controls.Add(new Label { Text = "Папка:", TextAlign=ContentAlignment.MiddleLeft, Dock=DockStyle.Fill, AutoSize=true },0,0);
            output.Dock=DockStyle.Fill; output.ReadOnly=true; output.Text=""; dest.Controls.Add(output,1,0);
            browse.Text="Выбрать…"; browse.Dock=DockStyle.Top; dest.Controls.Add(browse,2,0);
            layout.Controls.Add(dest,0,4);
            var action = new FlowLayoutPanel{ Dock=DockStyle.Fill, WrapContents=false };
            run.Text="Конвертировать"; run.AutoSize=true;
            var reset = new Button { Text="Рядом с исходниками", AutoSize=true };
            action.Controls.AddRange(new Control[]{run, reset});
            layout.Controls.Add(action,0,5);
            log.Multiline=true; log.ReadOnly=true; log.ScrollBars=ScrollBars.Vertical; log.Dock=DockStyle.Fill; log.WordWrap=true; layout.Controls.Add(log,0,6);
            status.Text="Готово · если папка не выбрана, результат рядом с исходником"; status.Dock=DockStyle.Fill; status.ForeColor=Color.DimGray; layout.Controls.Add(status,0,7);
            add.Click += (s,e)=> { using(var dlg=new OpenFileDialog{Multiselect=true,Filter="Все файлы|*.*"}) if(dlg.ShowDialog()==DialogResult.OK) AddPaths(dlg.FileNames); };
            remove.Click += (s,e)=>{ foreach(var item in files.SelectedItems.Cast<object>().ToArray()) files.Items.Remove(item); AddPaths(new string[0]); };
            browse.Click += (s,e)=>{using(var dlg=new FolderBrowserDialog{Description="Выберите папку для результатов",ShowNewFolderButton=true}) if(dlg.ShowDialog()==DialogResult.OK) output.Text=dlg.SelectedPath;};
            reset.Click += (s,e)=> { if (!busy) output.Clear(); };
            run.Click += async (s,e) => await Run();
            FormClosing += (s,e) => { if(busy){e.Cancel=true; status.Text="Дождитесь завершения конвертации."; } };
        }
        void AddPaths(IEnumerable<string> paths)
        {
            if (busy) return;
            foreach(string path in paths)
                if (File.Exists(path) && Core.AllFormats.Any(f => f.Mode==WheelMode.Convert && Core.Matches(path,f)) && !files.Items.Cast<string>().Any(x => String.Equals(x,path,StringComparison.OrdinalIgnoreCase))) files.Items.Add(path);
            if(files.Items.Count>0) {
                var first = files.Items[0].ToString();
                var selected=(Conversion)formats.SelectedItem; formats.Items.Clear(); formats.Items.AddRange(Core.AllFormats.Where(f=>f.Mode==WheelMode.Convert && files.Items.Cast<string>().All(p=>Core.Matches(p,f))).ToArray()); if(formats.Items.Count>0){formats.SelectedIndex=0;if(selected!=null&&formats.Items.Contains(selected))formats.SelectedItem=selected;}
            }
            status.Text="Файлов: " + files.Items.Count;
        }
        async Task Run()
        {
            if(busy || files.Items.Count==0 || formats.SelectedItem==null) return;
            busy=true; run.Enabled=add.Enabled=remove.Enabled=browse.Enabled=formats.Enabled=files.Enabled=false;
            var list=files.Items.Cast<string>().ToArray(); var format=(Conversion)formats.SelectedItem; string dir=output.Text;
            log.Clear(); int ok=0;
            try {
                if(WinQueueManager.Eligible(format)){
                    try{
                        if(durable==null)throw new IOException("Очередь недоступна. Закройте другую копию Rondo.");
                        var added=durable.Submit(list,format,dir);
                        status.Text="Добавлено в очередь: "+added.Count+(added.Count<list.Length?" · Пропущено: "+(list.Length-added.Count):"");
                        log.AppendText(status.Text+Environment.NewLine);
                        if(showQueue!=null)showQueue();
                    }catch(Exception ex){log.AppendText(ex.Message+Environment.NewLine);}
                    return;
                }
                for(int i=0;i<list.Length;i++){
                    status.Text=String.Format("Обработка {0}/{1}",i+1,list.Length);
                    try { string result=await Core.ConvertAsync(list[i],format,dir); log.AppendText("OK: "+result+Environment.NewLine); ok++; if(durable!=null)try{durable.NoteOutput(result);}catch{} }
                    catch(Exception ex){log.AppendText("Ошибка: "+Path.GetFileName(list[i])+" — "+ex.Message+Environment.NewLine);}
                }
                status.Text=String.Format("Завершено: {0}/{1}",ok,list.Length);
            } finally { busy=false; run.Enabled=add.Enabled=remove.Enabled=browse.Enabled=formats.Enabled=files.Enabled=true; }
        }
    }

    static class Program
    {
        [STAThread] static void Main(string[] args)
        {
            Native.SetProcessDPIAware();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if(args.Length>=4 && args[0]=="--queue-app-test"){
                try{
                    using(var q=new WinQueueManager(args[1])){
                        var f=WinQueueManager.Find(args[2]);
                        if(f==null)throw new IOException("Operation unavailable");
                        var files=args.Skip(3).ToArray();
                        q.Submit(files,f,null);
                        var deadline=DateTime.UtcNow.AddSeconds(90);
                        while(q.HasOutstanding&&DateTime.UtcNow<deadline){q.Step().GetAwaiter().GetResult();System.Threading.Thread.Sleep(60);}
                        var jobs=q.Ledger.Snapshot().Jobs;
                        using(var preview=new WinQueueForm(q)){if(preview.Handle==IntPtr.Zero)throw new IOException("Queue UI failed");}
                        foreach(var j in jobs)Console.WriteLine(j.Phase+": "+j.Source+" => "+(j.Output??j.Note));
                        Environment.ExitCode=jobs.Count==files.Length&&jobs.All(j=>j.Phase==WinJobPhase.Succeeded)?0:1;
                    }
                }catch(Exception e){Console.Error.WriteLine(e);Environment.ExitCode=1;}return;
            }
            if(args.Length==5&&args[0]=="--queue-watch-test"){
                try{
                    using(var q=new WinQueueManager(args[1])){
                        if(q.Ledger.Snapshot().Rules.Count==0)q.AddRule(args[2],WinQueueManager.Find(args[3]));
                        var until=DateTime.UtcNow.AddSeconds(Int32.Parse(args[4]));
                        while(DateTime.UtcNow<until){q.Step().GetAwaiter().GetResult();System.Threading.Thread.Sleep(250);}
                        Environment.ExitCode=0;
                    }
                }catch(Exception e){Console.Error.WriteLine(e);Environment.ExitCode=1;}return;
            }
            if(args.Length==2&&args[0]=="--capabilities"){
                File.WriteAllLines(args[1],new[]{"Blood="+Core.BloodAvailable,"FFmpeg="+(Engines.Ffmpeg!=null),"Pandoc="+(Engines.Pandoc!=null),"7-Zip="+(Engines.SevenZip!=null),"Poppler="+(Engines.PdfToPpm!=null&&Engines.PdfToText!=null),"qpdf="+(Engines.Qpdf!=null),"LibreOffice="+(Engines.Office!=null),"Operations="+Core.AllFormats.Length}.Concat(Core.AllFormats.Select(f=>f.Command)),new UTF8Encoding(false));
                return;
            }
            if (args.Length == 1 && args[0] == "--smoke-test") {
                using (var wheel = new RadialWheel((files,format)=>{}))
                using (var main = new MainForm()) {
                    Environment.ExitCode = wheel.Handle != IntPtr.Zero && main.Handle != IntPtr.Zero && RadialWheel.SectorIndex(221,80,2)==0 && RadialWheel.SectorIndex(221,221,2)==-1 ? 0 : 1;
                }
                return;
            }
            if(args.Length==2&&args[0]=="--render-menu"){
                using(var wheel=new RadialWheel((files,format)=>{}))wheel.RenderTest(args[1],new[]{"Пример.csv"},0);
                return;
            }
            if(args.Length>=3&&args[0]=="--render-file-menu"){
                using(var wheel=new RadialWheel((files,format)=>{}))wheel.RenderTest(args[1],new[]{args[2]},0);
                return;
            }
            var warm=Core.AllFormats.Length;
            Application.Run(new RondoContext(args));
        }
    }
}
