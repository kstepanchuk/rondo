using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace Rondo.Windows
{
    // NTFS identity + timestamps distinguish replacement and mutation, even at the same path.
    [DataContract] internal sealed class WinFileVersion
    {
        [DataMember] public uint Volume;
        [DataMember] public ulong Index;
        [DataMember] public long Size, Write, Created, Changed;
        [StructLayout(LayoutKind.Sequential)] struct FT {public uint Low,High;}
        [StructLayout(LayoutKind.Sequential)] struct Info
        {
            public uint Attributes; public FT Creation,Access,Write; public uint Serial,SizeHigh,SizeLow,Links,IndexHigh,IndexLow;
        }
        [StructLayout(LayoutKind.Sequential)] struct Basic
        { public long Creation,Access,Write,Change; public uint Attributes; }
        [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
        static extern SafeFileHandle CreateFile(string path,uint access,uint share,IntPtr security,uint disposition,uint flags,IntPtr template);
        [DllImport("kernel32.dll",SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)]
        static extern bool GetFileInformationByHandle(SafeFileHandle h,out Info info);
        [DllImport("kernel32.dll",SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)]
        static extern bool GetFileInformationByHandleEx(SafeFileHandle h,int kind,out Basic info,uint len);
        static long T(FT f){return unchecked((long)(((ulong)f.High<<32)|f.Low));}
        internal static WinFileVersion Read(string path)
        {
            // Access attributes only, open the reparse point itself instead of following it.
            string absolute=Path.GetFullPath(path);
            if(absolute.Length>=260&&!absolute.StartsWith(@"\\?\",StringComparison.Ordinal))
                absolute=absolute.StartsWith(@"\\",StringComparison.Ordinal)?@"\\?\UNC\"+absolute.Substring(2):@"\\?\"+absolute;
            using(var h=CreateFile(absolute,0x80,7,IntPtr.Zero,3,0x00200000,IntPtr.Zero)){
                Info i; Basic b;
                if(h.IsInvalid||!GetFileInformationByHandle(h,out i)||(i.Attributes&(0x10|0x400))!=0)return null;
                long change=GetFileInformationByHandleEx(h,0,out b,(uint)Marshal.SizeOf(typeof(Basic)))?b.Change:0;
                return new WinFileVersion{Volume=i.Serial,Index=((ulong)i.IndexHigh<<32)|i.IndexLow,
                    Size=unchecked((long)(((ulong)i.SizeHigh<<32)|i.SizeLow)),Created=T(i.Creation),Write=T(i.Write),Changed=change};
            }
        }
        internal bool Same(WinFileVersion other){return Published(other)&&Changed==other.Changed;}
        internal bool Published(WinFileVersion other){return other!=null&&Volume==other.Volume&&Index==other.Index&&Size==other.Size&&Write==other.Write&&Created==other.Created;}
    }
    // Watched folders and queue output must be ordinary directories. Refuse redirecting
    // path components rather than choosing an unexpected destination.
    internal static class WinDirectoryPath
    {
        internal static bool Ordinary(string path,bool allowMissingLeaf=false)
        {
            try{
                var current=new DirectoryInfo(Path.GetFullPath(path));bool first=true;
                while(current!=null){
                    try{
                        var attributes=File.GetAttributes(current.FullName);
                        if((attributes&FileAttributes.Directory)==0||(attributes&FileAttributes.ReparsePoint)!=0)return false;
                    }catch(FileNotFoundException){if(!first||!allowMissingLeaf)return false;}
                     catch(DirectoryNotFoundException){if(!first||!allowMissingLeaf)return false;}
                    current=current.Parent;first=false;
                }
                return true;
            }catch(IOException){return false;}catch(UnauthorizedAccessException){return false;}
        }
    }
    [DataContract] internal enum WinJobPhase
    {
        [EnumMember] Waiting,[EnumMember] Running,[EnumMember] Retrying,[EnumMember] Publishing,
        [EnumMember] Succeeded,[EnumMember] Skipped,[EnumMember] Failed,[EnumMember] Cancelled
    }
    [DataContract] internal sealed class WinPublishPlan
    {
        [DataMember] public string Stage, Destination;
        [DataMember] public WinFileVersion Version;
    }
    [DataContract] internal sealed class WinQueueJob
    {
        [DataMember] public string Id,Batch,Source,Operation,Title,OutputDirectory,WatchKey,Configuration,Note,Output;
        [DataMember] public WinFileVersion SourceVersion,OutputVersion;
        [DataMember] public WinPublishPlan Plan;
        [DataMember] public WinJobPhase Phase;
        [DataMember] public int Attempts,PublishAttempts;
        [DataMember] public long NotBefore;
        [DataMember] public bool CancelRequested;
        internal bool UnavailableSkip {get{return Phase==WinJobPhase.Skipped&&Note=="Инструмент этого правила недоступен.";}}
        internal bool Terminal {get{return Phase==WinJobPhase.Succeeded||Phase==WinJobPhase.Skipped||Phase==WinJobPhase.Failed||Phase==WinJobPhase.Cancelled;}}
        internal static WinQueueJob Create(string source,WinFileVersion version,string command,string title,string output,string config,string batch,string watch=null)
        {
            return new WinQueueJob{Id=Guid.NewGuid().ToString("N"),Batch=batch,Source=Path.GetFullPath(source),
                SourceVersion=version,Operation=command,Title=title,OutputDirectory=Path.GetFullPath(output),
                Configuration=config,Phase=WinJobPhase.Waiting,WatchKey=watch};
        }
    }
    [DataContract] internal sealed class WinWatchRule
    {
        [DataMember] public string Id,Folder,Operation,Title;
        [DataMember] public Dictionary<string,WinFileVersion> Baseline=new Dictionary<string,WinFileVersion>(StringComparer.OrdinalIgnoreCase);
        internal string Output {get{return Path.Combine(Folder,"Done");}}
    }
    [DataContract] internal sealed class WinJournal
    {
        [DataMember] public int Schema=1;
        [DataMember] public List<WinQueueJob> Jobs=new List<WinQueueJob>();
        [DataMember] public List<WinWatchRule> Rules=new List<WinWatchRule>();
        [DataMember] public Dictionary<string,WinFileVersion> KnownOutputs=new Dictionary<string,WinFileVersion>(StringComparer.OrdinalIgnoreCase);
    }
    internal sealed class WinTemporaryFailure : IOException {internal WinTemporaryFailure(string reason):base(reason){}}

    internal sealed class WinQueueLedger : IDisposable
    {
        internal const int MaxAttempts=3;
        readonly string file;
        readonly FileStream processLock;
        readonly object sync=new object();
        WinJournal data;
        string fatal;
        static DataContractJsonSerializer Serializer(){return new DataContractJsonSerializer(typeof(WinJournal),new DataContractJsonSerializerSettings{UseSimpleDictionaryFormat=true});}
        static byte[] Encode(WinJournal j){using(var m=new MemoryStream()){Serializer().WriteObject(m,j);return m.ToArray();}}
        static WinJournal Decode(byte[] b)
        {
            using(var m=new MemoryStream(b)){
                var j=(WinJournal)Serializer().ReadObject(m);
                if(j==null||j.Schema!=1||j.Jobs==null||j.Rules==null||j.KnownOutputs==null)throw new IOException("Неподдерживаемый журнал очереди.");
                j.KnownOutputs=new Dictionary<string,WinFileVersion>(j.KnownOutputs,StringComparer.OrdinalIgnoreCase);
                foreach(var r in j.Rules)r.Baseline=new Dictionary<string,WinFileVersion>(r.Baseline??new Dictionary<string,WinFileVersion>(),StringComparer.OrdinalIgnoreCase);
                return j;
            }
        }
        internal WinQueueLedger(string directory)
        {
            Directory.CreateDirectory(directory);
            file=Path.Combine(directory,"journal-v1.json");
            processLock=new FileStream(Path.Combine(directory,"queue.lock"),FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None);
            try{data=File.Exists(file)?Decode(File.ReadAllBytes(file)):new WinJournal();}catch{processLock.Dispose();throw;}
        }
        internal WinJournal Snapshot(){lock(sync)return Decode(Encode(data));}
        T Change<T>(Func<WinJournal,T> edit)
        {
            lock(sync){
                if(fatal!=null)throw new IOException(fatal);
                var next=Decode(Encode(data)); T result=edit(next);
                string temp=file+".tmp-"+Guid.NewGuid().ToString("N");
                try{
                    byte[] bytes=Encode(next);
                    using(var stream=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)){
                        stream.Write(bytes,0,bytes.Length);stream.Flush(true);
                    }
                    if(File.Exists(file))File.Replace(temp,file,null);
                    else File.Move(temp,file);
                    data=Decode(bytes); return result;
                }catch(Exception e){fatal="Журнал очереди недоступен: "+e.Message;throw;}
                finally{if(File.Exists(temp))try{File.Delete(temp);}catch{}}
            }
        }
        internal List<WinQueueJob> Enqueue(IEnumerable<WinQueueJob> jobs)
        {
            return Change(j=>{
                var added=new List<WinQueueJob>();
                foreach(var job in jobs){
                    if(job.WatchKey!=null&&!j.Rules.Any(r=>r.Id==job.WatchKey))continue;
                    if(job.WatchKey!=null&&j.Jobs.Any(x=>!x.UnavailableSkip&&x.WatchKey==job.WatchKey&&String.Equals(x.Source,job.Source,StringComparison.OrdinalIgnoreCase)&&x.SourceVersion.Same(job.SourceVersion)))continue;
                    j.Jobs.Add(job);added.Add(job);
                }return added;
            });
        }
        internal void Recover(){Change(j=>{foreach(var job in j.Jobs.Where(x=>x.Phase==WinJobPhase.Running)){
            if(job.CancelRequested)job.Phase=WinJobPhase.Cancelled;
            else if(job.Attempts>=MaxAttempts){job.Phase=WinJobPhase.Failed;job.Note="Прервано слишком много раз; повторите вручную.";}
            else{job.Phase=WinJobPhase.Waiting;job.Note="Прервано; исходник будет проверен перед повтором.";}
        } return 0;});}
        internal WinQueueJob Next(long now)
        {
            return Change(j=>{
                var publish=j.Jobs.FirstOrDefault(x=>x.Phase==WinJobPhase.Publishing&&x.NotBefore<=now);
                if(publish!=null)return publish;
                var job=j.Jobs.FirstOrDefault(x=>(x.Phase==WinJobPhase.Waiting||x.Phase==WinJobPhase.Retrying)&&x.NotBefore<=now);
                if(job!=null){job.Phase=WinJobPhase.Running;job.Attempts++;job.NotBefore=0;}
                return job;
            });
        }
        internal void Update(string id,Action<WinQueueJob> edit){Change(j=>{var item=j.Jobs.Single(x=>x.Id==id);edit(item);return 0;});}
        internal WinQueueJob Get(string id){return Snapshot().Jobs.FirstOrDefault(x=>x.Id==id);}
        internal bool Produced(string path,WinFileVersion stamp)
        {
            return Produced(Snapshot(),stamp);
        }
        internal static bool Produced(WinJournal j,WinFileVersion stamp)
        {
            if(j.KnownOutputs.Values.Any(known=>known.Published(stamp)))return true;
            return j.Jobs.Any(x=>(x.OutputVersion!=null&&x.OutputVersion.Published(stamp))||
                (x.Plan!=null&&x.Plan.Version.Published(stamp)));
        }
        internal void NoteOutput(string path)
        {
            var stamp=WinFileVersion.Read(path);if(stamp==null)return;path=Path.GetFullPath(path);
            Change(j=>{j.KnownOutputs[path]=stamp;return 0;});
        }
        internal void AddRule(WinWatchRule rule){Change(j=>{j.Rules.Add(rule);return 0;});}
        internal void RemoveRule(string id){Change(j=>{j.Rules.RemoveAll(r=>r.Id==id);return 0;});}
        internal void Retry(string id,string configuration)
        {
            Update(id,j=>{
                if(j.Phase!=WinJobPhase.Failed&&j.Phase!=WinJobPhase.Cancelled)throw new IOException("Задание не остановлено.");
                if(j.Plan==null&&!j.SourceVersion.Same(WinFileVersion.Read(j.Source)))throw new IOException("Исходник изменился или исчез. Выберите его заново.");
                j.Configuration=configuration;j.Attempts=0;j.PublishAttempts=0;j.NotBefore=0;j.Note=null;j.CancelRequested=false;
                j.Phase=j.Plan==null?WinJobPhase.Waiting:WinJobPhase.Publishing;
            });
        }
        internal void Cancel(){Change(j=>{foreach(var x in j.Jobs){
            if(x.Phase==WinJobPhase.Waiting||x.Phase==WinJobPhase.Retrying)x.Phase=WinJobPhase.Cancelled;
            else if(x.Phase==WinJobPhase.Running)x.CancelRequested=true;
        }return 0;});}
        public void Dispose(){processLock.Dispose();}
    }

    internal sealed class WinQueueExecutor
    {
        readonly WinQueueLedger ledger;
        readonly Func<WinQueueJob,string,Task<string>> convert;
        readonly Func<WinQueueJob,string> configuration;
        internal Func<long> Now=()=>DateTime.UtcNow.Ticks;
        internal Action AfterPlan,AfterMove,OnClaim;
        internal WinQueueExecutor(WinQueueLedger l,Func<WinQueueJob,string,Task<string>> op,Func<WinQueueJob,string> config)
        {ledger=l;convert=op;configuration=config;}
        static bool EqualPath(string a,string b){return String.Equals(Path.GetFullPath(a).TrimEnd('\\'),Path.GetFullPath(b).TrimEnd('\\'),StringComparison.OrdinalIgnoreCase);}
        static bool Exists(string path){try{File.GetAttributes(path);return true;}catch(FileNotFoundException){return false;}catch(DirectoryNotFoundException){return false;}}
        static string Unique(string folder,string name)
        {
            string root=Path.GetFileNameWithoutExtension(name),ext=Path.GetExtension(name);
            for(int i=1;i<=100000;i++){
                string p=Path.Combine(folder,root+(i==1?"":" ("+i+")")+ext);
                if(!Exists(p))return p;
            }
            throw new IOException("Нет свободного имени результата.");
        }
        static bool Transient(Exception e)
        {
            if(e is WinTemporaryFailure)return true;
            var io=e as IOException;
            if(io==null)return false;
            int code=io.HResult&0xffff;
            return code==32||code==33||code==170||code==21||code==121;
        }
        static long Delay(long now,int attempts){return now+TimeSpan.FromSeconds(attempts==1?2:8).Ticks;}
        internal async Task<WinQueueJob> RunOne()
        {
            if(!ledger.Snapshot().Jobs.Any(x=>(x.Phase==WinJobPhase.Waiting||x.Phase==WinJobPhase.Retrying||x.Phase==WinJobPhase.Publishing)&&x.NotBefore<=Now()))return null;
            var job=ledger.Next(Now());if(job==null)return null;if(OnClaim!=null)OnClaim();
            if(job.Phase==WinJobPhase.Publishing){Publish(job);return ledger.Get(job.Id);}
            string stage=null;bool manifest=false;
            try{
                if(!job.SourceVersion.Same(WinFileVersion.Read(job.Source)))throw new IOException("Исходник изменился или исчез. Выберите его заново.");
                if(configuration(job)!=job.Configuration)throw new IOException("Версия конвертации изменилась. Проверьте и повторите.");
                if(ledger.Get(job.Id).CancelRequested)throw new OperationCanceledException();
                if(job.WatchKey!=null&&!WinDirectoryPath.Ordinary(job.OutputDirectory,true))
                    throw new IOException("Папка результатов недоступна или перемещена.");
                Directory.CreateDirectory(job.OutputDirectory);
                if(job.WatchKey!=null&&!WinDirectoryPath.Ordinary(job.OutputDirectory))
                    throw new IOException("Папка результатов недоступна или перемещена.");
                stage=Path.Combine(job.OutputDirectory,".rondo-stage-"+job.Id.Substring(0,8)+"-"+Guid.NewGuid().ToString("N").Substring(0,12));
                if(Exists(stage)){stage=null;throw new IOException("Временная папка уже существует.");}
                Directory.CreateDirectory(stage);
                // Hidden on Windows, where a dot prefix alone does not hide a folder.
                try{File.SetAttributes(stage,File.GetAttributes(stage)|FileAttributes.Hidden);}catch{}
                string output=await convert(job,stage).ConfigureAwait(false);
                if(ledger.Get(job.Id).CancelRequested)throw new OperationCanceledException();
                if(!job.SourceVersion.Same(WinFileVersion.Read(job.Source)))throw new IOException("Исходник изменён во время работы.");
                if(configuration(job)!=job.Configuration)throw new IOException("Настройки изменились во время работы.");
                if(String.IsNullOrEmpty(output)||!EqualPath(Path.GetDirectoryName(output),stage)||Directory.Exists(output))
                    throw new IOException("Операция не вернула один обычный файл в staging.");
                var stamp=WinFileVersion.Read(output);if(stamp==null)throw new IOException("Результат недоступен.");
                if(Directory.GetFileSystemEntries(stage).Length!=1)throw new IOException("Операция создала дополнительные файлы; результат не опубликован.");
                using(var stream=new FileStream(output,FileMode.Open,FileAccess.ReadWrite,FileShare.Read))stream.Flush(true);
                var plan=new WinPublishPlan{Stage=Path.GetFullPath(output),Version=stamp,Destination=Unique(job.OutputDirectory,Path.GetFileName(output))};
                manifest=true; // uncertain journal write must retain staging
                ledger.Update(job.Id,j=>{if(j.CancelRequested)throw new OperationCanceledException();j.Plan=plan;j.Phase=WinJobPhase.Publishing;j.Note=null;});
            }catch(Exception e){
                if(!manifest&&stage!=null&&Directory.Exists(stage)){
                    try{ // only files directly in the uniquely-created staging folder
                        if((File.GetAttributes(stage)&FileAttributes.ReparsePoint)==0){
                            foreach(string member in Directory.GetFiles(stage))
                                if((File.GetAttributes(member)&FileAttributes.ReparsePoint)==0)File.Delete(member);
                            Directory.Delete(stage,false);
                        }
                    }catch{}
                }
                ledger.Update(job.Id,j=>{
                    j.Note=e.Message;
                    if(j.CancelRequested||e is OperationCanceledException)j.Phase=WinJobPhase.Cancelled;
                    else if(j.Attempts<WinQueueLedger.MaxAttempts&&Transient(e)){j.Phase=WinJobPhase.Retrying;j.NotBefore=Delay(Now(),j.Attempts);}
                    else j.Phase=WinJobPhase.Failed;
                });
                return ledger.Get(job.Id);
            }
            if(AfterPlan!=null)AfterPlan(); // test-only failure injection, outside failure handler
            Publish(ledger.Get(job.Id));return ledger.Get(job.Id);
        }
        void Publish(WinQueueJob job)
        {
            var plan=job.Plan;if(plan==null){Fail(job.Id,"Нет журнала публикации.");return;}
            string stageFolder=Path.GetDirectoryName(plan.Stage);
            if(!EqualPath(Path.GetDirectoryName(stageFolder),job.OutputDirectory)||!(Path.GetFileName(stageFolder).StartsWith(".rondo-stage-"+job.Id+"-",StringComparison.Ordinal)||Path.GetFileName(stageFolder).StartsWith(".rondo-stage-"+job.Id.Substring(0,8)+"-",StringComparison.Ordinal))||
               !EqualPath(Path.GetDirectoryName(plan.Destination),job.OutputDirectory)){Fail(job.Id,"Некорректный путь публикации.");return;}
            if(job.WatchKey!=null&&!WinDirectoryPath.Ordinary(job.OutputDirectory)){Fail(job.Id,"Папка результатов недоступна или перемещена.");return;}
            var staged=WinFileVersion.Read(plan.Stage);var dest=WinFileVersion.Read(plan.Destination);
            if(staged==null&&plan.Version.Published(dest)){Finish(job.Id,plan);return;}
            if(!plan.Version.Published(staged)){Fail(job.Id,"Подготовленный результат изменён или отсутствует.");return;}
            if((File.GetAttributes(stageFolder)&FileAttributes.ReparsePoint)!=0){Fail(job.Id,"Некорректная staging-папка.");return;}
            for(int i=0;i<100;i++){
                try{File.Move(plan.Stage,plan.Destination);}
                catch(IOException e){
                    if(Exists(plan.Destination)){
                        plan.Destination=Unique(job.OutputDirectory,Path.GetFileName(plan.Stage));
                        ledger.Update(job.Id,j=>j.Plan=plan);continue;
                    }
                    ledger.Update(job.Id,j=>{
                        j.PublishAttempts++;j.Note=e.Message;
                        if(j.PublishAttempts<WinQueueLedger.MaxAttempts&&Transient(e))j.NotBefore=Delay(Now(),j.PublishAttempts);
                        else j.Phase=WinJobPhase.Failed;
                    });return;
                }catch(Exception e){Fail(job.Id,e.Message);return;}
                if(AfterMove!=null)AfterMove(); // test-only process termination
                Finish(job.Id,plan);return;
            }
            Fail(job.Id,"Слишком много коллизий имени.");
        }
        void Fail(string id,string note){ledger.Update(id,j=>{j.Phase=WinJobPhase.Failed;j.Note=note;});}
        void Finish(string id,WinPublishPlan plan)
        {
            var stamp=WinFileVersion.Read(plan.Destination);
            if(!plan.Version.Published(stamp)){Fail(id,"Сохранённый файл изменился до проверки.");return;}
            ledger.Update(id,j=>{j.Phase=WinJobPhase.Succeeded;j.Output=plan.Destination;j.OutputVersion=stamp;j.Plan=null;j.Note=null;j.NotBefore=0;});
            try{Directory.Delete(Path.GetDirectoryName(plan.Stage),false);}catch{}
        }
    }
}

