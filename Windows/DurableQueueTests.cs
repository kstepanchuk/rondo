using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Collections.Generic;

namespace Rondo.Windows
{
    internal static class DurableQueueTests
    {
        static readonly Encoding Utf8=new UTF8Encoding(false,true);
        static void Check(bool ok,string name){if(!ok)throw new Exception("FAIL: "+name);Console.WriteLine("PASS: "+name);}
        static string FileAt(string dir,string name,string text="source"){
            Directory.CreateDirectory(dir);string p=Path.Combine(dir,name);File.WriteAllText(p,text,Utf8);return p;
        }
        static WinQueueJob Job(string p,string outDir,string batch=null,string watch=null,string config="v1")
        {return WinQueueJob.Create(p,WinFileVersion.Read(p),"fixture","Fixture",outDir,config,batch??Guid.NewGuid().ToString("N"),watch);}
        static Task<string> Produce(WinQueueJob j,string stage)
        {return Task.FromResult(FileAt(stage,Path.GetFileNameWithoutExtension(j.Source)+".json","result"));}
        static WinQueueJob Run(WinQueueExecutor ex){return ex.RunOne().GetAwaiter().GetResult();}
        internal static void Test(string root)
        {
            if(Directory.Exists(root))throw new IOException("Use new test directory");
            Directory.CreateDirectory(root);
            string input=Path.Combine(root,"in"),output=Path.Combine(root,"out"),journal=Path.Combine(root,"journal");
            string a=FileAt(input,"первый.csv"),b=FileAt(input,"bad.csv"),c=FileAt(input,"next.csv");
            WinQueueLedger l=new WinQueueLedger(journal);
            bool locked=false;try{using(var second=new WinQueueLedger(journal)){} }catch(IOException){locked=true;}
            Check(locked,"exclusive process journal lock");
            string batch=Guid.NewGuid().ToString("N");var ja=Job(a,output,batch);var jb=Job(b,output,batch);var jc=Job(c,output,batch);
            l.Enqueue(new[]{ja,jb,jc});var calls=new Dictionary<string,int>();long clock=DateTime.UtcNow.Ticks;
            var ex=new WinQueueExecutor(l,(j,stage)=>{
                if(!calls.ContainsKey(j.Id))calls[j.Id]=0;calls[j.Id]++;
                if(j.Id==ja.Id&&calls[j.Id]==1)throw new WinTemporaryFailure("busy");
                if(j.Id==jb.Id)throw new InvalidDataException("bad");
                return Produce(j,stage);
            },j=>"v1");ex.Now=()=>clock;
            Run(ex);Check(l.Get(ja.Id).Phase==WinJobPhase.Retrying,"bounded backoff starts");
            Run(ex);Check(l.Get(jb.Id).Phase==WinJobPhase.Failed&&calls[jb.Id]==1,"permanent failure");
            Run(ex);Check(l.Get(jc.Id).Phase==WinJobPhase.Succeeded,"batch sibling survives");
            Check(Run(ex)==null,"backoff not yet due");clock+=TimeSpan.FromSeconds(3).Ticks;
            Run(ex);Check(l.Get(ja.Id).Phase==WinJobPhase.Succeeded&&l.Get(ja.Id).Attempts==2,"successful retry");
            l.Retry(jb.Id,"v1");ex=new WinQueueExecutor(l,Produce,j=>"v1");Run(ex);Check(l.Get(jb.Id).Phase==WinJobPhase.Succeeded,"manual retry");
            var changed=Job(FileAt(input,"changed.csv"),output);l.Enqueue(new[]{changed});File.WriteAllText(changed.Source,"replacement",Utf8);
            Run(ex);Check(l.Get(changed.Id).Phase==WinJobPhase.Failed,"changed source refused");
            bool refused=false;try{l.Retry(changed.Id,"v1");}catch(IOException){refused=true;}Check(refused,"changed source manual retry refused");
            var busy=Job(FileAt(input,"busy.csv"),output);l.Enqueue(new[]{busy});ex=new WinQueueExecutor(l,(j,st)=>{throw new WinTemporaryFailure("busy");},j=>"v1");
            ex.Now=()=>clock;for(int i=0;i<3;i++){Run(ex);clock+=TimeSpan.FromSeconds(10).Ticks;}
            Check(l.Get(busy.Id).Phase==WinJobPhase.Failed&&l.Get(busy.Id).Attempts==3,"retry cap");
            var interrupted=Job(FileAt(input,"interrupted.csv"),output);l.Enqueue(new[]{interrupted});l.Next(clock);
            l.Dispose();l=new WinQueueLedger(journal);l.Recover();Check(l.Get(interrupted.Id).Phase==WinJobPhase.Waiting,"running job recovered");
            ex=new WinQueueExecutor(l,Produce,j=>"v1");Run(ex);Check(l.Get(interrupted.Id).Phase==WinJobPhase.Succeeded,"interrupted job resumed");
            var manifest=Job(FileAt(input,"manifest.csv"),output);l.Enqueue(new[]{manifest});
            ex.AfterPlan=()=>{throw new InvalidOperationException("crash before move");};
            bool failed=false;try{Run(ex);}catch(InvalidOperationException){failed=true;}Check(failed,"crash before move injected");
            var held=l.Get(manifest.Id);Check(held.Phase==WinJobPhase.Publishing&&held.Output==null,"not successful before publication");
            File.WriteAllText(held.Plan.Destination,"preserve",Utf8);
            l.Dispose();l=new WinQueueLedger(journal);l.Recover();ex=new WinQueueExecutor(l,(j,st)=>{throw new Exception("must not reconvert");},j=>"v1");
            Run(ex);Check(l.Get(manifest.Id).Phase==WinJobPhase.Succeeded&&l.Get(manifest.Id).Output!=held.Plan.Destination,"manifest collision recovered");
            Check(File.ReadAllText(held.Plan.Destination,Utf8)=="preserve","existing output preserved");
            var moved=Job(FileAt(input,"moved.csv"),output);l.Enqueue(new[]{moved});ex=new WinQueueExecutor(l,Produce,j=>"v1");
            ex.AfterMove=()=>{throw new InvalidOperationException("crash after move");};
            failed=false;try{Run(ex);}catch(InvalidOperationException){failed=true;}Check(failed,"crash after move injected");
            var stored=l.Get(moved.Id);Check(stored.Phase==WinJobPhase.Publishing&&File.Exists(stored.Plan.Destination),"rename exists before journal success");
            l.Dispose();l=new WinQueueLedger(journal);l.Recover();ex=new WinQueueExecutor(l,(j,st)=>{throw new Exception("must not reconvert");},j=>"v1");
            Run(ex);Check(l.Get(moved.Id).Phase==WinJobPhase.Succeeded&&l.Get(moved.Id).Output==stored.Plan.Destination,"exact output recovered");
            Check(Directory.GetFiles(output,"moved*.json").Length==1,"no duplicate after restart");
            var mid=Job(FileAt(input,"mid.csv"),output);l.Enqueue(new[]{mid});ex=new WinQueueExecutor(l,(j,st)=>{
                var ret=Produce(j,st);File.WriteAllText(j.Source,"modified",Utf8);return ret;
            },j=>"v1");Run(ex);Check(l.Get(mid.Id).Phase==WinJobPhase.Failed&&!File.Exists(Path.Combine(output,"mid.json")),"source changed during conversion prevents publish");
            var ca=Job(FileAt(input,"cancel.csv"),output);var cb=Job(FileAt(input,"waiting.csv"),output);l.Enqueue(new[]{ca,cb});
            ex=new WinQueueExecutor(l,(j,st)=>{var ret=Produce(j,st);l.Cancel();return ret;},j=>"v1");
            Run(ex);Check(l.Get(ca.Id).Phase==WinJobPhase.Cancelled&&l.Get(cb.Id).Phase==WinJobPhase.Cancelled,"running and waiting cancellation");
            Check(!File.Exists(Path.Combine(output,"cancel.json")),"cancel produces no result");
            var cfg=Job(FileAt(input,"config.csv"),output,null,null,"old");l.Enqueue(new[]{cfg});
            Run(ex);Check(l.Get(cfg.Id).Phase==WinJobPhase.Failed,"configuration changed: explicit retry required");
            var watch=FileAt(input,"watch.csv");var wj=Job(watch,output,null,"watch");
            l.AddRule(new WinWatchRule{Id="watch",Folder=input,Operation="fixture",Title="Fixture",Baseline=new Dictionary<string,WinFileVersion>{{a,WinFileVersion.Read(a)}}});
            Check(l.Enqueue(new[]{wj}).Count==1&&l.Enqueue(new[]{Job(watch,output,null,"watch")}).Count==0,"watch version dedup");
            File.WriteAllText(watch,"another version",Utf8);
            Check(l.Enqueue(new[]{Job(watch,output,null,"watch")}).Count==1,"same path replacement creates new job");
            var pending=Job(FileAt(input,"pending.csv"),output,null,"watch");
            pending.Phase=WinJobPhase.Skipped;pending.Note="Инструмент этого правила недоступен.";
            Check(l.Enqueue(new[]{pending}).Count==1&&l.Enqueue(new[]{Job(pending.Source,output,null,"watch")}).Count==1,"old unavailable watch job can resume");
            Check(WinDirectoryPath.Ordinary(input)&&WinDirectoryPath.Ordinary(Path.Combine(input,"new-folder"),true)&&!WinDirectoryPath.Ordinary(a),"ordinary directory and new leaf checks");
            string deep=output;while(deep.Length<155){deep=Path.Combine(deep,new string('d',Math.Min(30,155-deep.Length)));Directory.CreateDirectory(deep);}
            string longName=new string('x',Math.Max(12,210-deep.Length-6))+".csv";
            var longJob=Job(FileAt(deep,longName),deep);
            l.Enqueue(new[]{longJob});
            // Keep this test isolated from waiting watch fixtures.
            foreach(var fixture in l.Snapshot().Jobs.Where(x=>x.WatchKey!=null&&!x.Terminal))l.Update(fixture.Id,x=>x.Phase=WinJobPhase.Cancelled);
            ex=new WinQueueExecutor(l,Produce,j=>"v1");Run(ex);
            Check(l.Get(longJob.Id).Phase==WinJobPhase.Succeeded&&File.Exists(l.Get(longJob.Id).Output),"queue preserves long ordinary filename");
            var published=l.Get(moved.Id);Check(l.Produced(published.Output,published.OutputVersion),"known queue output excluded");
            l.Dispose();l=new WinQueueLedger(journal);
            Check(l.Snapshot().Rules.Single().Baseline.ContainsKey(a),"watch baseline survived restart");
            Check(l.Snapshot().Jobs.Any(x=>x.Id==wj.Id),"watch job survived restart");
            l.Dispose();
            Console.WriteLine("OK durable Windows queue failure injection");
        }
        internal static void Crash(string root,string mode)
        {
            string journal=Path.Combine(root,"journal");
            if(mode!="resume"){
                if(Directory.Exists(root))throw new IOException("Use fresh crash fixture");
                string f=FileAt(root,"fixture.csv");string output=Path.Combine(root,"out");
                using(var l=new WinQueueLedger(journal)){
                    l.Enqueue(new[]{Job(f,output)});var ex=new WinQueueExecutor(l,Produce,j=>"v1");
                    if(mode=="plan")ex.AfterPlan=()=>Environment.Exit(42);
                    else if(mode=="move")ex.AfterMove=()=>Environment.Exit(42);
                    else throw new IOException("Unknown crash mode");
                    Run(ex);throw new IOException("Injection missed");
                }
            }else{
                using(var l=new WinQueueLedger(journal)){
                    l.Recover();Check(l.Snapshot().Jobs.Single().Phase==WinJobPhase.Publishing,"process death persisted manifest");
                    var ex=new WinQueueExecutor(l,(j,s)=>{throw new IOException("must not reconvert");},j=>"v1");Run(ex);
                    var job=l.Snapshot().Jobs.Single();Check(job.Phase==WinJobPhase.Succeeded,"process restart publishes exactly one");
                    Check(Directory.GetFiles(Path.Combine(root,"out"),"*.json").Length==1&&File.ReadAllText(job.Output,Utf8)=="result","actual output verified");
                }
            }
        }
        static int Main(string[] args)
        {
            try{if(args.Length==2)Crash(args[0],args[1]);else if(args.Length==1)Test(args[0]);else throw new Exception("fixture path required");return 0;}
            catch(Exception e){Console.Error.WriteLine(e);return 1;}
        }
    }
}

