using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace Rondo.Windows
{
    internal static class BatchTools
    {
        static readonly string[] ImageExt="jpg jpeg png gif bmp tiff tif".Split(' ');
        static readonly string[] AudioExt="wav mp3 m4a aac flac ogg opus aiff aif wma".Split(' ');
        static bool Of(string path,string[] group){return group.Contains(Path.GetExtension(path).TrimStart('.').ToLowerInvariant());}
        internal static WheelCommand[] Commands(WheelMode mode,string[] files)
        {
            if(files.Length<2||files.Any(p=>!File.Exists(p)))return new WheelCommand[0];
            var list=new List<WheelCommand>();
            if(mode==WheelMode.Actions)list.Add(new WheelCommand("batch-zip","ZIP всех","Общий архив","\uE8B7"));
            if((mode==WheelMode.Tools||mode==WheelMode.Convert)&&Engines.Qpdf!=null&&files.All(p=>Of(p,ImageExt)||Of(p,new[]{"pdf"})))
                list.Add(new WheelCommand("batch-pdf","Объединить PDF","Один документ","\uE8A5"));
            if(mode==WheelMode.Tools&&files.All(p=>Of(p,ImageExt))&&files.Length<=30)
                list.Add(new WheelCommand("batch-collage","Коллаж","До 30 фото","\uE8A5"));
            if(mode==WheelMode.Convert&&Engines.Ffmpeg!=null&&Engines.Encoder("libx264")&&files.Length==2&&files.Count(p=>Of(p,ImageExt))==1&&files.Count(p=>Of(p,AudioExt))==1)
                list.Add(new WheelCommand("batch-image-video","Фото + аудио","MP4","\uE8A5"));
            return list.ToArray();
        }
        internal static bool IsBatch(string id){return id.StartsWith("batch-");}
        internal static async Task<string> Execute(string[] files,string id)
        {
            if(!Commands(WheelMode.Convert,files).Concat(Commands(WheelMode.Tools,files)).Concat(Commands(WheelMode.Actions,files)).Any(c=>c.Id==id))
                throw new IOException("Операция недоступна для этих файлов.");
            string ext=id=="batch-zip"?"zip":id=="batch-pdf"?"pdf":id=="batch-collage"?"png":"mp4";
            string name=id=="batch-zip"?"Архив":id=="batch-pdf"?"Объединённый":id=="batch-collage"?"Коллаж":"Видео";
            string directory=Path.GetDirectoryName(Path.GetFullPath(files[0]));
            string staging=Path.Combine(directory,".rondo-"+Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(staging);
            try{
                string target=Path.Combine(staging,"out."+ext);
                if(id=="batch-zip"){
                    await Task.Run(()=>{
                        using(var f=new FileStream(target,FileMode.CreateNew,FileAccess.Write))
                        using(var archive=new ZipArchive(f,ZipArchiveMode.Create,false,Encoding.UTF8)){
                            var used=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                            foreach(var s in files){
                                string member=Path.GetFileName(s);int i=1;
                                while(!used.Add(member))member=Path.GetFileNameWithoutExtension(s)+" ("+(i++)+")"+Path.GetExtension(s);
                                var e=archive.CreateEntry(member,CompressionLevel.Optimal);
                                using(var input=File.OpenRead(s))using(var output=e.Open())input.CopyTo(output);
                            }
                        }
                    }).ConfigureAwait(false);
                }else if(id=="batch-pdf"){
                    var args=new List<string>{"--empty","--pages"};int n=0;
                    foreach(var s in files.OrderBy(p=>Path.GetFileName(p),StringComparer.CurrentCultureIgnoreCase)){
                        if(Of(s,ImageExt)){
                            string pdf=Path.Combine(staging,"img-"+(n++)+".pdf");
                            var op=Core.AllFormats.Single(f=>f.Command=="img-pdf");
                            await op.Handler(s,pdf).ConfigureAwait(false);
                            args.Add(pdf);
                        }else args.Add(s);
                        args.Add("1-z");
                    }
                    args.Add("--");args.Add(target);
                    await Engines.Run(Engines.Qpdf,args,600).ConfigureAwait(false);
                }else if(id=="batch-image-video"){
                    string image=files.First(p=>Of(p,ImageExt)),audio=files.First(p=>Of(p,AudioExt));
                    await Engines.Run(Engines.Ffmpeg,new[]{"-hide_banner","-nostdin","-loglevel","error","-n","-protocol_whitelist","file,pipe","-loop","1","-i",image,"-protocol_whitelist","file,pipe","-i",audio,
                        "-vf","scale=trunc(iw/2)*2:trunc(ih/2)*2","-c:v","libx264","-tune","stillimage","-pix_fmt","yuv420p","-r","25","-c:a","aac","-b:a","192k","-shortest","-movflags","+faststart",target},1800).ConfigureAwait(false);
                }else if(id=="batch-collage"){
                    await Task.Run(()=>{
                        int cols=(int)Math.Ceiling(Math.Sqrt(files.Length)),rows=(files.Length+cols-1)/cols,size=400;
                        using(var b=new Bitmap(cols*size,rows*size,PixelFormat.Format24bppRgb))
                        using(var g=Graphics.FromImage(b)){
                            g.Clear(Color.White);g.InterpolationMode=System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
                            int i=0;
                            foreach(string s in files.OrderBy(p=>Path.GetFileName(p),StringComparer.CurrentCultureIgnoreCase)){
                                using(var img=new Bitmap(s)){
                                    float k=Math.Min((float)size/img.Width,(float)size/img.Height);float w=img.Width*k,h=img.Height*k;
                                    g.DrawImage(img,new RectangleF((i%cols)*size+(size-w)/2,(i/cols)*size+(size-h)/2,w,h));
                                }
                                i++;
                            }
                            b.Save(target,ImageFormat.Png);
                        }
                    }).ConfigureAwait(false);
                }
                if(!File.Exists(target)||new FileInfo(target).Length==0)throw new IOException("Не создан результат.");
                for(int i=0;i<10000;i++){
                    string output=Path.Combine(directory,name+(i==0?"":" ("+i+")")+"."+ext);
                    try{File.Move(target,output);return output;}catch(IOException){if(!File.Exists(output)&&!Directory.Exists(output))throw;}
                }
                throw new IOException("Не удалось выбрать безопасное имя.");
            }finally{Directory.Delete(staging,true);}
        }
    }
}
