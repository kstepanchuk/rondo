using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Rondo.Windows
{
    internal sealed class WinQueueManager : IDisposable
    {
        internal readonly WinQueueLedger Ledger;
        readonly WinQueueExecutor executor;
        readonly Func<string,Conversion> resolve;
        readonly Dictionary<string,Dictionary<string,Observation>> observations=new Dictionary<string,Dictionary<string,Observation>>();
        sealed class Observation {internal WinFileVersion Version;internal long When;}
        System.Threading.Timer timer;
        int working;
        volatile bool disposed,failed;
        internal event Action Changed;
        internal event Action<WinQueueJob> Completed;
        internal event Action<string> Error;
        internal static string DefaultDirectory {get{return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Rondo","Queue-v1");}}
        static readonly Lazy<string> AppHash=new Lazy<string>(()=>HashFile(Assembly.GetExecutingAssembly().Location));
        static string HashFile(string path){using(var f=File.OpenRead(path))using(var sha=SHA256.Create())return BitConverter.ToString(sha.ComputeHash(f)).Replace("-","");}
        internal static bool Eligible(Conversion f)
        {
            return f!=null&&!f.Command.StartsWith("unpack",StringComparison.Ordinal)
                && f.Command!="pdf-explode"&&f.Command!="pdf-split"&&f.Command!="slides-png";
        }
        internal static Conversion Find(string id){return Core.AllFormats.FirstOrDefault(x=>x.Command==id&&Eligible(x));}
        internal static string Configuration(string id)
        {
            // Fixed parameters are encoded in the executable. Detect package/engine updates,
            // not just a filename; require explicit retry rather than changing a recovered job.
            var tools=new[]{Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"rondo-blood-core.exe"),Engines.Ffmpeg,Engines.Ffprobe,
                Engines.Pandoc,Engines.SevenZip,Engines.PdfToText,Engines.PdfToPpm,Engines.Qpdf,Engines.Office};
            var versions=tools.Select(p=>String.IsNullOrEmpty(p)||!File.Exists(p)?"missing":
                new FileInfo(p).Length+":"+File.GetLastWriteTimeUtc(p).Ticks);
            return "win-queue-v1|"+AppHash.Value+"|"+id+"|"+String.Join("|",versions);
        }
        internal WinQueueManager(string directory,Func<string,Conversion> resolver=null)
        {
            resolve=resolver??Find;
            Ledger=new WinQueueLedger(directory);
            try{
                Ledger.Recover();
                executor=new WinQueueExecutor(Ledger,(job,stage)=>{
                    var format=resolve(job.Operation);
                    if(format==null||!Core.Matches(job.Source,format))throw new IOException("Операция недоступна для исходника.");
                    return Core.ConvertAsync(job.Source,format,stage);
                },job=>Configuration(job.Operation));
                executor.OnClaim=Notify;
            }catch{Ledger.Dispose();throw;}
        }
        void Notify(){if(!disposed&&Changed!=null)Changed();}
        void Signal(string message){if(!disposed&&Error!=null)Error(message);}
        internal bool HasOutstanding {get{return !disposed&&Ledger.Snapshot().Jobs.Any(x=>!x.Terminal);}}
        internal bool Running {get{return Volatile.Read(ref working)!=0;}}
        internal void Start()
        {
            if(timer!=null)return;
            timer=new System.Threading.Timer(async _=>{
                if(disposed||failed||Interlocked.CompareExchange(ref working,1,0)!=0)return;
                if(disposed){Interlocked.Exchange(ref working,0);Ledger.Dispose();return;}
                try{
                    Scan();
                    var result=await executor.RunOne().ConfigureAwait(false);
                    if(result!=null){Notify();if(result.Terminal&&Completed!=null&&!disposed)Completed(result);}
                }catch(Exception e){failed=true;Signal("Очередь остановлена: "+e.Message);}
                finally{Interlocked.Exchange(ref working,0);if(disposed)Ledger.Dispose();}
            },null,0,500);
        }
        internal async Task<WinQueueJob> Step()
        {
            Scan();return await executor.RunOne().ConfigureAwait(false);
        }
        internal List<WinQueueJob> Submit(string[] files,Conversion format,string directory)
        {
            if(failed||disposed)throw new IOException("Очередь остановлена.");
            if(!Eligible(format))throw new IOException("Операция не поддерживает восстановление.");
            var batch=Guid.NewGuid().ToString("N");var cfg=Configuration(format.Command);var jobs=new List<WinQueueJob>();
            foreach(string path in files){
                var version=WinFileVersion.Read(path);if(version==null||!Core.Matches(path,format))continue;
                string output=String.IsNullOrWhiteSpace(directory)?Path.GetDirectoryName(Path.GetFullPath(path)):directory;
                jobs.Add(WinQueueJob.Create(path,version,format.Command,format.Title,output,cfg,batch));
            }
            if(jobs.Count==0)throw new IOException("Нет доступных обычных файлов для этой операции.");
            var result=Ledger.Enqueue(jobs);Notify();return result;
        }
        internal void Retry(string id)
        {
            var j=Ledger.Get(id);if(j==null)throw new IOException("Задание не найдено.");
            Ledger.Retry(id,Configuration(j.Operation));Notify();
        }
        internal void RetryStopped()
        {
            var errors=new List<string>();
            foreach(var j in Ledger.Snapshot().Jobs.Where(x=>x.Phase==WinJobPhase.Failed||x.Phase==WinJobPhase.Cancelled))
                try{Ledger.Retry(j.Id,Configuration(j.Operation));}catch(Exception e){errors.Add(Path.GetFileName(j.Source)+": "+e.Message);}
            Notify();if(errors.Count>0)throw new IOException(String.Join(Environment.NewLine,errors));
        }
        internal void Cancel(){Ledger.Cancel();Notify();}
        internal void NoteOutput(string p){Ledger.NoteOutput(p);}
        static bool Within(string root,string path)
        {
            string r=Path.GetFullPath(root).TrimEnd('\\'),p=Path.GetFullPath(path).TrimEnd('\\');
            return String.Equals(r,p,StringComparison.OrdinalIgnoreCase)||p.StartsWith(r+"\\",StringComparison.OrdinalIgnoreCase);
        }
        static Dictionary<string,WinFileVersion> Files(string folder)
        {
            try{
                if(!WinDirectoryPath.Ordinary(folder))return null;
                var result=new Dictionary<string,WinFileVersion>(StringComparer.OrdinalIgnoreCase);
                foreach(var f in Directory.EnumerateFiles(folder)){
                    if(Path.GetFileName(f).StartsWith(".",StringComparison.Ordinal))continue;
                    try{
                        if((File.GetAttributes(f)&(FileAttributes.Hidden|FileAttributes.ReparsePoint))!=0)continue;
                        var stamp=WinFileVersion.Read(f);if(stamp!=null)result[Path.GetFullPath(f)]=stamp;
                    }catch(IOException){}catch(UnauthorizedAccessException){}
                }return result;
            }catch(IOException){return null;}catch(UnauthorizedAccessException){return null;}
        }
        internal WinWatchRule AddRule(string folder,Conversion format)
        {
            if(!Eligible(format))throw new IOException("Операция не поддерживает восстановление.");
            folder=Path.GetFullPath(folder).TrimEnd('\\');if(folder.EndsWith(":"))folder+="\\";
            if(folder.IndexOf(".rondo-stage-",StringComparison.OrdinalIgnoreCase)>=0)throw new IOException("Нельзя наблюдать за staging.");
            var entries=Files(folder);if(entries==null)throw new IOException("Папка недоступна или является ссылкой.");
            var j=Ledger.Snapshot(); var output=Path.Combine(folder,"Done");
            if(!WinDirectoryPath.Ordinary(output,true))throw new IOException("Папка результатов недоступна или перемещена.");
            if(j.Rules.Any(r=>Within(r.Output,folder)||Within(output,r.Folder)||String.Equals(r.Folder,folder,StringComparison.OrdinalIgnoreCase)&&r.Operation==format.Command))
                throw new IOException("Повторная папка или конфликт с папкой результатов.");
            var rnew=new WinWatchRule{Id=Guid.NewGuid().ToString("N"),Folder=folder,Operation=format.Command,Title=format.Title,Baseline=entries};
            Ledger.AddRule(rnew);Notify();return rnew;
        }
        internal void RemoveRule(string id){Ledger.RemoveRule(id);Notify();}
        internal void Scan()
        {
            var state=Ledger.Snapshot();var now=DateTime.UtcNow.Ticks;
            foreach(var rule in state.Rules){
                if(state.Rules.Any(r=>Within(r.Output,rule.Folder))||rule.Folder.IndexOf(".rondo-stage-",StringComparison.OrdinalIgnoreCase)>=0)continue;
                var entries=Files(rule.Folder);if(entries==null||!WinDirectoryPath.Ordinary(rule.Output,true))continue;
                // Keep the rule and source versions pending while the optional engine is unavailable.
                // No terminal job is created because installation may be completed later.
                var format=resolve(rule.Operation);
                if(format==null){observations.Remove(rule.Id);continue;}
                Dictionary<string,Observation> seen;
                if(!observations.TryGetValue(rule.Id,out seen))observations[rule.Id]=seen=new Dictionary<string,Observation>(StringComparer.OrdinalIgnoreCase);
                foreach(var path in seen.Keys.ToArray())if(!entries.ContainsKey(path)||!seen[path].Version.Same(entries[path]))seen.Remove(path);
                foreach(var pair in entries){
                    WinFileVersion baseline;var path=pair.Key;var version=pair.Value;
                    if(rule.Baseline.TryGetValue(path,out baseline)&&baseline.Same(version)||WinQueueLedger.Produced(state,version)||
                       state.Jobs.Any(j=>!j.UnavailableSkip&&j.WatchKey==rule.Id&&String.Equals(j.Source,path,StringComparison.OrdinalIgnoreCase)&&j.SourceVersion.Same(version))){seen.Remove(path);continue;}
                    if(!Core.Matches(path,format))continue; // unrelated source extensions; never process blindly
                    Observation observed;
                    if(!seen.TryGetValue(path,out observed)){seen[path]=new Observation{Version=version,When=now};continue;}
                    if(now-observed.When<TimeSpan.FromSeconds(2).Ticks||!version.Same(WinFileVersion.Read(path)))continue;
                    // If the user removed this rule while scanning, a stale snapshot must not re-enqueue.
                    var latest=Ledger.Snapshot();
                    if(!latest.Rules.Any(r=>r.Id==rule.Id)||WinQueueLedger.Produced(latest,version)){seen.Remove(path);continue;}
                    var job=WinQueueJob.Create(path,version,rule.Operation,rule.Title,rule.Output,Configuration(rule.Operation),Guid.NewGuid().ToString("N"),rule.Id);
                    var added=Ledger.Enqueue(new[]{job});seen.Remove(path);if(added.Count>0)Notify();
                }
            }
        }
        public void Dispose()
        {
            disposed=true;if(timer!=null){timer.Dispose();timer=null;}
            // Keep the process lock until an in-flight publish finishes (or process exits).
            if(Volatile.Read(ref working)==0)Ledger.Dispose();
        }
    }

    internal sealed class WinQueueForm : Form
    {
        readonly WinQueueManager manager;
        readonly ListView jobs=new ListView(),rules=new ListView();
        readonly Label summary=new Label();
        readonly ComboBox operations=new ComboBox();
        internal WinQueueForm(WinQueueManager m)
        {
            manager=m;Text="Rondo — очередь";Icon=AppIcon.Value;Width=870;Height=590;MinimumSize=new Size(650,430);
            StartPosition=FormStartPosition.CenterScreen;AutoScaleMode=AutoScaleMode.Dpi;Font=new Font("Segoe UI",10F);
            var tabs=new TabControl{Dock=DockStyle.Fill};
            var qp=new TabPage("Очередь");var wp=new TabPage("Папки-наблюдатели");tabs.TabPages.AddRange(new[]{qp,wp});Controls.Add(tabs);
            var qlayout=new TableLayoutPanel{Dock=DockStyle.Fill,Padding=new Padding(12),ColumnCount=1,RowCount=3};qp.Controls.Add(qlayout);
            qlayout.RowStyles.Add(new RowStyle(SizeType.Absolute,32));qlayout.RowStyles.Add(new RowStyle(SizeType.Percent,100));qlayout.RowStyles.Add(new RowStyle(SizeType.Absolute,45));
            summary.Dock=DockStyle.Fill;qlayout.Controls.Add(summary,0,0);
            Configure(jobs,new[]{"Файл","Операция","Статус","Попытки","Примечание / результат"},new[]{170,135,105,65,295});
            qlayout.Controls.Add(jobs,0,1);
            var controls=new FlowLayoutPanel{Dock=DockStyle.Fill,WrapContents=false};
            controls.Controls.Add(Button("Повторить",()=>{var id=Selected(jobs);if(id!=null)manager.Retry(id);}));
            controls.Controls.Add(Button("Повторить ошибки",manager.RetryStopped));
            controls.Controls.Add(Button("Отменить очередь",manager.Cancel));
            controls.Controls.Add(Button("Показать результат",()=>{
                var id=Selected(jobs);var j=manager.Ledger.Get(id);
                if(j!=null&&!String.IsNullOrEmpty(j.Output)&&File.Exists(j.Output))
                    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("explorer.exe","/select,"+Engines.Quote(j.Output)){UseShellExecute=false});
            }));
            qlayout.Controls.Add(controls,0,2);
            var wlayout=new TableLayoutPanel{Dock=DockStyle.Fill,Padding=new Padding(12),ColumnCount=1,RowCount=3};wp.Controls.Add(wlayout);
            wlayout.RowStyles.Add(new RowStyle(SizeType.Absolute,48));wlayout.RowStyles.Add(new RowStyle(SizeType.Percent,100));wlayout.RowStyles.Add(new RowStyle(SizeType.Absolute,44));
            wlayout.Controls.Add(new Label{Text="Новые и изменённые файлы после остановки записи добавляются в очередь. Результат — подпапка Done; исходники не перезаписываются.",Dock=DockStyle.Fill},0,0);
            Configure(rules,new[]{"Папка","Операция","Результаты"},new[]{350,170,250});wlayout.Controls.Add(rules,0,1);
            var wcontrols=new FlowLayoutPanel{Dock=DockStyle.Fill,WrapContents=false};
            operations.DropDownStyle=ComboBoxStyle.DropDownList;operations.Width=220;
            operations.Items.AddRange(Core.AllFormats.Where(WinQueueManager.Eligible).Cast<object>().ToArray());
            if(operations.Items.Count>0)operations.SelectedIndex=0;
            wcontrols.Controls.Add(operations);
            wcontrols.Controls.Add(Button("Добавить папку…",()=>{
                if(operations.SelectedItem==null)return;
                using(var dialog=new FolderBrowserDialog{Description="Выберите папку для наблюдения"})if(dialog.ShowDialog()==DialogResult.OK)
                    manager.AddRule(dialog.SelectedPath,(Conversion)operations.SelectedItem);
            }));
            wcontrols.Controls.Add(Button("Убрать правило",()=>{var id=Selected(rules);if(id!=null)manager.RemoveRule(id);}));
            wlayout.Controls.Add(wcontrols,0,2);
            RefreshState();
        }
        static void Configure(ListView view,string[] columns,int[] widths)
        {view.Dock=DockStyle.Fill;view.View=View.Details;view.FullRowSelect=true;view.MultiSelect=false;for(int i=0;i<columns.Length;i++)view.Columns.Add(columns[i],widths[i]);}
        static string Selected(ListView view){return view.SelectedItems.Count==0?null:(string)view.SelectedItems[0].Tag;}
        Button Button(string text,Action action){var b=new Button{Text=text,AutoSize=true};b.Click+=(s,e)=>{try{action();RefreshState();}catch(Exception ex){MessageBox.Show(ex.Message,"Rondo",MessageBoxButtons.OK,MessageBoxIcon.Warning);}};return b;}
        static string Phase(WinJobPhase p){
            switch(p){case WinJobPhase.Waiting:return "В очереди";case WinJobPhase.Running:return "В работе";case WinJobPhase.Retrying:return "Повтор";case WinJobPhase.Publishing:return "Сохранение";case WinJobPhase.Succeeded:return "Готово";case WinJobPhase.Skipped:return "Пропущено";case WinJobPhase.Cancelled:return "Отменено";default:return "Ошибка";}
        }
        internal void RefreshState()
        {
            if(IsDisposed)return;var state=manager.Ledger.Snapshot();
            summary.Text="В работе и ожидании: "+state.Jobs.Count(j=>!j.Terminal)+" · Завершено: "+state.Jobs.Count(j=>j.Phase==WinJobPhase.Succeeded);
            var selected=Selected(jobs);jobs.BeginUpdate();jobs.Items.Clear();
            foreach(var j in state.Jobs.AsEnumerable().Reverse()){
                var item=new ListViewItem(new[]{Path.GetFileName(j.Source),(j.WatchKey==null?"":"Папка · ")+j.Title,Phase(j.Phase),j.Attempts.ToString(),j.Output??j.Note??""}){Tag=j.Id,Selected=j.Id==selected};jobs.Items.Add(item);
            }jobs.EndUpdate();
            selected=Selected(rules);rules.BeginUpdate();rules.Items.Clear();
            foreach(var r in state.Rules)rules.Items.Add(new ListViewItem(new[]{r.Folder,r.Title+(WinQueueManager.Find(r.Operation)==null?" (ожидает движок)":""),r.Output}){Tag=r.Id,Selected=r.Id==selected});rules.EndUpdate();
        }
    }
}

