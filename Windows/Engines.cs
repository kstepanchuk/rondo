using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace Rondo.Windows
{
    // All external tools are app-private. No PATH lookup or unrequested installs.
    internal static class Engines
    {
        static readonly string Root=AppDomain.CurrentDomain.BaseDirectory;
        internal static string Tool(string kind,string exe)
        {
            string p=Path.Combine(Root,"tools",kind,exe+".exe");
            return File.Exists(p)?p:null;
        }
        internal static string Ffmpeg {get{return Tool("ffmpeg","ffmpeg");}}
        internal static string Ffprobe {get{return Tool("ffmpeg","ffprobe");}}
        internal static string Pandoc {get{return Tool("pandoc","pandoc");}}
        internal static string SevenZip {get{return Tool("7zip","7za");}}
        internal static string PdfToText {get{return Tool("poppler","pdftotext");}}
        internal static string PdfToPpm {get{return Tool("poppler","pdftoppm");}}
        internal static string Qpdf {get{return Tool("qpdf","qpdf");}}
        static string FindOffice()
        {
            var portable=Path.Combine(Root,"tools","libreoffice","program","soffice.com"); if(!File.Exists(portable))portable=Tool("libreoffice","program\\soffice");
            if(portable!=null)return portable;
            var installed=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"LibreOffice","program","soffice.exe");
            return File.Exists(installed)?installed:null;
        }
        internal static string Office {get{return FindOffice();}}
        // Windows CommandLineToArgvW-compatible quoting; every argument is data.
        internal static string Quote(string s)
        {
            var b=new StringBuilder("\"");int n=0;
            foreach(char c in s){
                if(c=='\\'){n++;continue;}
                if(c=='"'){b.Append('\\',n*2+1);b.Append('"');}
                else{b.Append('\\',n);b.Append(c);}
                n=0;
            }
            b.Append('\\',n*2);b.Append('"');return b.ToString();
        }
        internal static async Task<string> Run(string exe,IEnumerable<string> args,int seconds=300,string wd=null)
        {
            if(exe==null||!File.Exists(exe))throw new IOException("Не найден локальный инструмент.");
            var info=new ProcessStartInfo(exe,String.Join(" ",args.Select(Quote))){
                WorkingDirectory=wd??Path.GetDirectoryName(exe),
                CreateNoWindow=true,UseShellExecute=false,RedirectStandardInput=true,
                RedirectStandardOutput=true,RedirectStandardError=true,StandardOutputEncoding=Encoding.UTF8,StandardErrorEncoding=Encoding.UTF8};
            using(var p=Process.Start(info)){
                p.StandardInput.Close();
                var stdout=p.StandardOutput.ReadToEndAsync();var stderr=p.StandardError.ReadToEndAsync();
                if(!await Task.Run(()=>p.WaitForExit(seconds*1000)).ConfigureAwait(false)){
                    try{p.Kill();}catch{}; throw new IOException("Превышено время обработки.");
                }
                await Task.WhenAll(stdout,stderr).ConfigureAwait(false);
                // qpdf 3 means completed with warnings, so fail closed rather than publish uncertain result.
                if(p.ExitCode!=0)throw new IOException(Path.GetFileName(exe)+": "+Tail(stderr.Result+"\n"+stdout.Result,3000));
                return stdout.Result;
            }
        }
        static string Tail(string s,int count){return s.Length>count?s.Substring(s.Length-count):s;}
        internal static async Task<string> Ff(string input,string output,params string[] flags)
        {
            // Only local input protocols; never let a media file fetch remote resources.
            var args=new List<string>{"-hide_banner","-nostdin","-loglevel","error","-n","-protocol_whitelist","file,pipe,crypto","-i",input};
            args.AddRange(flags);args.Add(output);
            return await Run(Ffmpeg,args,1800).ConfigureAwait(false);
        }
        static string[] Flags(params string[] args){return args;}
        static string[] Append(string[] a,params string[] b){return a.Concat(b).ToArray();}
        static readonly string[] H264={"-c:v","libx264","-preset","medium","-crf","20","-vf","scale=trunc(iw/2)*2:trunc(ih/2)*2","-pix_fmt","yuv420p","-c:a","aac","-b:a","160k"};
        static readonly string Video="mp4 mov mkv webm avi m4v mpg mpeg ts mts m2ts wmv flv 3gp dv h264 264 h265 hevc 265 dav";
        static readonly string Audio="mp3 wav m4a aac flac ogg opus aiff aif wma mka ac3";
        static readonly string Image="jpg jpeg png gif bmp tiff tif webp avif";
        static readonly string NativeImage="jpg jpeg png gif bmp tiff tif";

        static readonly string TextDoc="docx odt rtf txt html htm md markdown epub";
        static readonly string OfficeDoc="doc docx odt rtf txt html htm ppt pptx odp xls xlsx ods csv";
        // Ext groups contain only filenames for supported local demuxer families.
        static Conversion Make(string source,string target,string id,string title,string group,Func<string,string,Task> run,
            WheelMode mode=WheelMode.Convert,string suffix="",string detail=null)
        {return new Conversion(source,target,id,title,group,run,mode,suffix,detail);}
        static Conversion Media(string source,string target,string id,string title,string group,string[] args,WheelMode mode=WheelMode.Convert,string suffix="")
        {return Make(source,target,id,title,group,async(s,d)=>{await Ff(s,d,args).ConfigureAwait(false);},mode,suffix);}
        static Conversion P(string dst,string source= null)
        {
            string input=source??TextDoc;
            return Make("DOC",dst,"pandoc-"+dst,dst.ToUpperInvariant(),input,async(s,d)=>{
                string ext=Path.GetExtension(s).TrimStart('.').ToLowerInvariant();
                string from=ext=="txt"?"markdown":ext=="htm"?"html":ext=="md"?"markdown":ext;
                string to=dst=="txt"?"plain":dst=="md"?"gfm":dst;
                if(from=="markdown")from="markdown";
                // Sandbox prevents reading external resources from input HTML or markup.
                await Run(Pandoc,new[]{"--sandbox","--from",from,"--to",to,s,"-o",d},600).ConfigureAwait(false);
            });
        }
        static Conversion LO(string target,string source,string id,string title)
        {return Make("OFFICE",target,id,title,source,async(s,d)=>{
            string folder=Path.Combine(Path.GetDirectoryName(d),"lo-"+Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(folder);
            string profile=Path.Combine(Path.GetTempPath(),"RLO-"+Guid.NewGuid().ToString("N").Substring(0,12));
            try{
                Directory.CreateDirectory(Path.Combine(profile,"user")); File.WriteAllText(Path.Combine(profile,"user","registrymodifications.xcu"),"<oor:items xmlns:oor=\"http://openoffice.org/2001/registry\"><item oor:path=\"/org.openoffice.Office.Common/Security/Scripting\"><prop oor:name=\"MacroSecurityLevel\" oor:op=\"fuse\"><value>3</value></prop></item></oor:items>",new UTF8Encoding(false));
                var uri=new Uri(profile+Path.DirectorySeparatorChar).AbsoluteUri;
                await Run(Office,new[]{"-env:UserInstallation="+uri,"--headless","--nologo","--nodefault","--norestore","--convert-to",target,"--outdir",folder,s},600).ConfigureAwait(false);
                string result=Path.Combine(folder,Path.GetFileNameWithoutExtension(s)+"."+target);
                if(!File.Exists(result))throw new IOException("LibreOffice не создал результат.");
                File.Move(result,d);
            }finally{DeleteOwned(folder);DeleteOwned(profile);}
        });}
        static void DeleteOwned(string folder){
            for(int i=0;i<5;i++){
                try{if(Directory.Exists(folder))Directory.Delete(folder,true);return;}
                catch(IOException){System.Threading.Thread.Sleep(150);}
                catch(UnauthorizedAccessException){System.Threading.Thread.Sleep(150);}
            }
            // Only temporary app-owned files remain; do not mask conversion success.
        }
        static string[] FfEncoders()
        {
            if(Ffmpeg==null)return new string[0];
            try{return Run(Ffmpeg,new[]{"-hide_banner","-encoders"},10).GetAwaiter().GetResult().Split('\n');}
            catch{return new string[0];}
        }
        static string[] FfFilters()
        {
            if(Ffmpeg==null)return new string[0];
            try{return Run(Ffmpeg,new[]{"-hide_banner","-filters"},10).GetAwaiter().GetResult().Split('\n');}
            catch{return new string[0];}
        }
        static bool Has(string[] list,string name){return list.Any(l=>l.Split(new[]{' ','\t'},StringSplitOptions.RemoveEmptyEntries).Skip(1).Take(1).Contains(name));}
        static readonly object catalogLock=new object();
        static string catalogVersion;
        static Conversion[] cachedCatalog;
        static string[] encoders=new string[0], filters=new string[0];
        static string Signature(string path)
        {
            if(path==null)return "-";
            try{var f=new FileInfo(path);return f.Exists?path+"|"+f.Length+"|"+f.LastWriteTimeUtc.Ticks:"-";}
            catch(IOException){return "-";}catch(UnauthorizedAccessException){return "-";}
        }
        internal static bool Encoder(string name){var available=Catalog;return Has(encoders,name);}
        internal static bool Filter(string name){var available=Catalog;return Has(filters,name);}
        internal static Conversion[] Catalog
        {
            get {
                lock(catalogLock){
                    string version=String.Join(";",new[]{Ffmpeg,Ffprobe,Pandoc,SevenZip,PdfToText,PdfToPpm,Qpdf,Office}.Select(Signature));
                    if(cachedCatalog==null||catalogVersion!=version){
                        encoders=FfEncoders();filters=FfFilters();
                        cachedCatalog=Build();catalogVersion=version;
                    }
                    return cachedCatalog;
                }
            }
        }
        static Conversion[] Build()
        {
            var c=new List<Conversion>();
            if(Ffmpeg!=null){
                // Formats appear only when encoders actually exist in this FFmpeg build.
                if(Has(encoders,"libx264")){
                    c.Add(Media("VIDEO","mp4","ff-mp4","MP4",Video,Append(H264,"-movflags","+faststart")));
                    c.Add(Media("VIDEO","mov","ff-mov","MOV",Video,H264));
                    c.Add(Media("VIDEO","mp4","v-720","720p",Video,Flags("-vf","scale=-2:min(720\\,ih)","-c:v","libx264","-pix_fmt","yuv420p","-crf","23","-c:a","aac","-movflags","+faststart"),WheelMode.Tools," 720p"));
                    c.Add(Media("VIDEO","mp4","v-rot","Поворот 90°",Video,Flags("-vf","transpose=1","-c:v","libx264","-crf","20","-pix_fmt","yuv420p","-c:a","aac"),WheelMode.Tools," rotated"));
                    c.Add(Media("VIDEO","mp4","v-small","Сжать",Video,Flags("-vf","scale=trunc(iw/2)*2:trunc(ih/2)*2","-c:v","libx264","-crf","28","-preset","medium","-pix_fmt","yuv420p","-c:a","aac","-b:a","128k","-movflags","+faststart"),WheelMode.Tools," small"));
                    c.Add(Media("VIDEO","mp4","v-vertical","Вертикаль 9:16",Video,Flags("-vf","crop=min(iw\\,ih*9/16):min(ih\\,iw*16/9),scale=1080:1920,setsar=1","-c:v","libx264","-crf","21","-pix_fmt","yuv420p","-c:a","aac"),WheelMode.Tools," 9x16"));
                    c.Add(Make("VIDEO","mp4","v-fast","Ускорить ×2",Video,async(s,d)=>{
                        await Ff(s,d,"-vf","setpts=0.5*PTS","-af","atempo=2.0","-c:v","libx264","-crf","21","-pix_fmt","yuv420p","-c:a","aac").ConfigureAwait(false);
                    },WheelMode.Tools," x2"));
                    if(Has(filters,"zscale")&&Has(filters,"tonemap")){
                        c.Add(Make("HDR","mp4","hdr-sdr","HDR → SDR",Video,async(s,d)=>{
                            // Require explicit PQ or HLG signaling rather than guessing color transfer.
                            if(Ffprobe==null)throw new IOException("Нужен ffprobe.");
                            var tr=(await Run(Ffprobe,new[]{"-v","error","-select_streams","v:0","-show_entries","stream=color_transfer","-of","csv=p=0",s},30).ConfigureAwait(false)).Trim();
                            if(tr!="smpte2084"&&tr!="arib-std-b67")throw new IOException("В видео нет подтверждённой HDR PQ/HLG метки.");
                            await Ff(s,d,"-vf","zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=tonemap=hable:desat=2,zscale=t=bt709:m=bt709:r=tv,format=yuv420p","-c:v","libx264","-crf","20","-c:a","aac","-color_primaries","bt709","-color_trc","bt709","-colorspace","bt709","-movflags","+faststart").ConfigureAwait(false);
                        },WheelMode.Tools," SDR"));
                    }
                }
                if(Has(encoders,"libvpx-vp9"))c.Add(Media("VIDEO","webm","ff-webm","WebM",Video,Flags("-c:v","libvpx-vp9","-crf","32","-b:v","0","-c:a","libopus")));
                if(Has(encoders,"gif"))c.Add(Media("VIDEO","gif","ff-video-gif","GIF",Video,Flags("-vf","fps=12,scale=min(720\\,iw):-2:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse","-loop","0","-an")));
                if(Has(encoders,"libmp3lame"))c.Add(Media("MEDIA","mp3","ff-mp3","MP3",Video+" "+Audio,Flags("-vn","-c:a","libmp3lame","-q:a","2")));
                if(Has(encoders,"pcm_s16le"))c.Add(Media("MEDIA","wav","ff-wav","WAV",Audio+" "+Video,Flags("-vn","-c:a","pcm_s16le")));
                if(Has(encoders,"aac"))c.Add(Media("MEDIA","m4a","ff-m4a","M4A",Audio+" "+Video,Flags("-vn","-c:a","aac","-b:a","192k")));
                if(Has(encoders,"flac"))c.Add(Media("MEDIA","flac","ff-flac","FLAC",Audio+" "+Video,Flags("-vn","-c:a","flac")));
                if(Has(encoders,"libopus"))c.Add(Media("MEDIA","ogg","ff-ogg","OGG",Audio+" "+Video,Flags("-vn","-c:a","libopus","-b:a","128k")));
                if(Has(encoders,"hap")){
                    foreach(string mode in new[]{"hap","hap_alpha","hap_q"}){
                        var m=mode;
                        c.Add(Media("VIDEO","mov","ff-"+m,m=="hap"?"HAP":m=="hap_alpha"?"HAP Alpha":"HAP Q",Video+" "+Image,Flags("-vf","pad=ceil(iw/4)*4:ceil(ih/4)*4","-c:v","hap","-format",m,"-c:a","pcm_s16le"),WheelMode.Convert," "+m));
                    }
                }
                c.Add(Media("VIDEO","png","v-frame","Первый кадр",Video,Flags("-frames:v","1","-update","1","-an"),WheelMode.Tools," frame"));
                c.Add(Media("VIDEO","srt","v-subs","Субтитры → SRT",Video,Flags("-map","0:s:0","-c:s","srt"),WheelMode.Tools," subtitles"));
                c.Add(Media("VIDEO","mp4","v-remux","Перепаковать MP4",Video,Flags("-map","0:v?","-map","0:a?","-c","copy","-movflags","+faststart"),WheelMode.Tools," rewrap"));
                c.Add(Media("VIDEO","mp4","v-mute","Без звука",Video,Flags("-map","0:v","-c:v","copy","-an"),WheelMode.Tools," muted"));
                if(Has(encoders,"libmp3lame")){
                    c.Add(Media("AUDIO","mp3","a-normal","Нормализация",Audio,Flags("-vn","-af","loudnorm=I=-16:LRA=11:TP=-1.5","-c:a","libmp3lame","-q:a","2"),WheelMode.Tools," normalized"));
                    c.Add(Media("AUDIO","mp3","a-mono","Моно",Audio,Flags("-vn","-ac","1","-c:a","libmp3lame","-q:a","2"),WheelMode.Tools," mono"));
                    c.Add(Media("AUDIO","mp3","a-speed","Ускорить ×2",Audio,Flags("-vn","-af","atempo=2.0","-c:a","libmp3lame","-q:a","2"),WheelMode.Tools," x2"));
                }
                if(Has(encoders,"pcm_s16le"))c.Add(Media("AUDIO","wav","a-48k","WAV 48 кГц",Audio,Flags("-vn","-ar","48000","-ac","2","-c:a","pcm_s16le"),WheelMode.Tools," 48k"));
                // Image targets: GDI+ handles simple formats; FFmpeg adds WebP/AVIF.
                if(Has(encoders,"libwebp"))c.Add(Media("IMAGE","webp","img-webp","WebP",Image,Flags("-frames:v","1","-c:v","libwebp","-quality","85","-an")));
                if(Has(encoders,"libaom-av1"))c.Add(Media("IMAGE","avif","img-avif","AVIF",Image,Flags("-frames:v","1","-c:v","libaom-av1","-crf","28","-still-picture","1","-an")));
                foreach(string target in new[]{"jpg","png","tiff","gif","bmp"}) {
                    string t=target;
                    c.Add(Media("IMAGE",t,"img-"+t,t.ToUpperInvariant(),Image,Flags("-frames:v","1","-update","1","-an")));
                }
                c.Add(Media("IMAGE","png","img-half","Уменьшить ×0.5",Image,Flags("-vf","scale=max(1\\,iw/2):max(1\\,ih/2)","-frames:v","1","-update","1"),WheelMode.Tools," small"));
                c.Add(Media("IMAGE","png","img-rot","Поворот 90°",Image,Flags("-vf","transpose=1","-frames:v","1","-update","1"),WheelMode.Tools," rotated"));
                c.Add(Media("IMAGE","png","img-flip","Отразить",Image,Flags("-vf","hflip","-frames:v","1","-update","1"),WheelMode.Tools," flipped"));
                c.Add(Media("IMAGE","png","square","Квадрат",Image,Flags("-vf","crop=min(iw\\,ih):min(iw\\,ih)","-frames:v","1","-update","1"),WheelMode.Tools," square"));
                c.Add(Media("IMAGE","jpg","web","Для веба",Image,Flags("-vf","scale=min(iw\\,1920):-1","-frames:v","1","-map_metadata","-1","-q:v","3","-update","1"),WheelMode.Tools," web"));
                c.Add(Media("IMAGE","png","img-exif","Без EXIF и GPS",Image,Flags("-map_metadata","-1","-frames:v","1","-update","1"),WheelMode.Tools," clean"));
            } else{
                // No external tool needed for classic still images.
                foreach(string target in new[]{"jpg","png","tiff","gif","bmp"}){
                    var t=target;c.Add(Make("IMAGE",t,"img-"+t,t.ToUpperInvariant(),NativeImage,(s,d)=>Task.Run(()=>NativeImageConvert(s,d,t))));
                }
            }
            c.Add(Make("IMAGE","pdf","img-pdf","PDF",NativeImage,(s,d)=>Task.Run(()=>ImagePdf(s,d))));
            if(Pandoc!=null){
                foreach(string target in new[]{"docx","rtf","txt","html","md","odt","epub"})c.Add(P(target));
            }
            if(Office!=null){
                c.Add(LO("pdf",OfficeDoc,"office-pdf","PDF"));
                c.Add(LO("xlsx","xls ods csv","office-xlsx","XLSX"));
                c.Add(LO("csv","xls ods","office-csv","CSV"));
                c.Add(LO("docx","doc","office-docx","DOCX"));
                c.Add(LO("rtf","doc","office-rtf","RTF"));
                c.Add(LO("txt","doc","office-txt","TXT"));
                c.Add(LO("odt","doc","office-odt","ODT"));
                if(Pandoc!=null)c.Add(Make("DOC","pdf","md-pdf","PDF","md markdown",async(s,d)=>{
                    var docx=Path.Combine(Path.GetDirectoryName(d),"markdown.docx");
                    await Run(Pandoc,new[]{"--sandbox","--from","markdown","--to","docx",s,"-o",docx},300).ConfigureAwait(false);
                    await LO("pdf","docx","office-pdf","PDF").Handler(docx,d).ConfigureAwait(false);
                }));
                if(PdfToPpm!=null)c.Add(Make("OFFICE",null,"slides-png","Слайды PNG","ppt pptx odp",async(s,d)=>{
                    string pdf=Path.Combine(Path.GetDirectoryName(d),"slides.pdf");
                    await LO("pdf","ppt pptx odp","office-pdf","PDF").Handler(s,pdf).ConfigureAwait(false);
                    Directory.CreateDirectory(d);
                    await Run(PdfToPpm,new[]{"-r","144","-png",pdf,Path.Combine(d,"slide")},600).ConfigureAwait(false);
                    if(Directory.GetFiles(d,"*.png").Length==0)throw new IOException("Нет слайдов.");
                },WheelMode.Tools," slides"));
            }
            if(PdfToText!=null)c.Add(Make("PDF","txt","pdf-txt","TXT","pdf",async(s,d)=>{await Run(PdfToText,new[]{"-enc","UTF-8",s,d},300).ConfigureAwait(false);}));
            if(PdfToPpm!=null)c.Add(Make("PDF","png","pdf-png","PNG (1 стр.)","pdf",async(s,d)=>{
                string prefix=Path.Combine(Path.GetDirectoryName(d),Path.GetFileNameWithoutExtension(d));
                await Run(PdfToPpm,new[]{"-f","1","-l","1","-r","144","-singlefile","-png",s,prefix},300).ConfigureAwait(false);
            }));
            if(PdfToPpm!=null)c.Add(Make("PDF",null,"pdf-explode","Все страницы PNG","pdf",async(s,d)=>{
                Directory.CreateDirectory(d);
                await Run(PdfToPpm,new[]{"-r","144","-png",s,Path.Combine(d,"page")},600).ConfigureAwait(false);
                if(Directory.GetFiles(d,"*.png").Length==0)throw new IOException("В PDF нет страниц.");
            },WheelMode.Tools," pages"));
            if(Qpdf!=null){
                c.Add(Make("PDF","pdf","pdf-rot","Поворот 90°","pdf",async(s,d)=>{await Run(Qpdf,new[]{s,"--rotate=+90:1-z",d}).ConfigureAwait(false);},WheelMode.Tools," rotated"));
                c.Add(Make("PDF","pdf","pdf-small","Сжать PDF","pdf",async(s,d)=>{await Run(Qpdf,new[]{s,"--object-streams=generate","--recompress-flate","--compression-level=9",d}).ConfigureAwait(false);},WheelMode.Tools," small"));
                c.Add(Make("PDF",null,"pdf-split","Разделить PDF","pdf",async(s,d)=>{
                    Directory.CreateDirectory(d);
                    await Run(Qpdf,new[]{s,"--split-pages",Path.Combine(d,"page-%d.pdf")},600).ConfigureAwait(false);
                    if(Directory.GetFiles(d,"*.pdf").Length==0)throw new IOException("В PDF нет страниц.");
                },WheelMode.Tools," split"));
            }
            c.Add(Make("FILE","zip","zip","ZIP","*",(s,d)=>Task.Run(()=>ZipOne(s,d)),WheelMode.Actions));
            if(SevenZip!=null)c.Add(Make("FILE","7z","7z","7z","*",async(s,d)=>{await Run(SevenZip,new[]{"a","-t7z","-mx=5","-bsp0","-bd",d,"--",Path.GetFileName(s)},600,Path.GetDirectoryName(s)).ConfigureAwait(false);},WheelMode.Actions));
            c.Add(Make("ARCHIVE",null,"unpack","Распаковать","zip",(s,d)=>Task.Run(()=>Unzip(s,d)),WheelMode.Actions," extracted"));
            if(SevenZip!=null)c.Add(Make("ARCHIVE",null,"unpack-7z","Распаковать","7z",Unpack7z,WheelMode.Actions," extracted"));
            c.Add(Make("TEXT",null,"text-utf8","В UTF-8","txt csv md markdown srt vtt log json yaml yml html htm",(s,d)=>Task.Run(()=>ToUtf8(s,d)),WheelMode.Tools," UTF8"));
            return c.Concat(Tables.Operations()).ToArray();
        }
        internal static void NativeImageConvert(string s,string d,string ext)
        {
            using(var source=ImageFromPath(s))
            using(var bm=new Bitmap(source.Width,source.Height,PixelFormat.Format32bppArgb)){
                using(var g=Graphics.FromImage(bm)){g.Clear(ext=="jpg"?Color.White:Color.Transparent);g.DrawImage(source,0,0,bm.Width,bm.Height);}
                var fmt=ext=="jpg"?ImageFormat.Jpeg:ext=="tiff"?ImageFormat.Tiff:ext=="gif"?ImageFormat.Gif:ext=="bmp"?ImageFormat.Bmp:ImageFormat.Png;
                bm.Save(d,fmt);
            }
        }
        static Bitmap ImageFromPath(string s){return new Bitmap(s);}
        // Small image-only PDF (single JPEG image object; no external resource links).
        static void ImagePdf(string s,string d)
        {
            using(var src=ImageFromPath(s))
            using(var flat=new Bitmap(src.Width,src.Height,PixelFormat.Format24bppRgb))
            using(var img=new MemoryStream())
            using(var fs=File.Create(d)){
                using(var g=Graphics.FromImage(flat)){g.Clear(Color.White);g.DrawImage(src,0,0,flat.Width,flat.Height);}
                flat.Save(img,ImageFormat.Jpeg);
                int w=flat.Width,h=flat.Height;double dpi=96;double pw=w*72/dpi,ph=h*72/dpi;
                // Keep physical page dimensions within PDF viewer limits.
                double k=Math.Min(1,14400/Math.Max(pw,ph));pw*=k;ph*=k;
                string sw=pw.ToString("0.###",CultureInfo.InvariantCulture),sh=ph.ToString("0.###",CultureInfo.InvariantCulture);
                var offsets=new List<long>();
                Action<string> write=t=>{var b=Encoding.ASCII.GetBytes(t);fs.Write(b,0,b.Length);};
                Action<int,string> obj=(i,t)=>{offsets.Add(fs.Position);write(i+" 0 obj\n"+t+"\nendobj\n");};
                write("%PDF-1.4\n");
                obj(1,"<< /Type /Catalog /Pages 2 0 R >>");
                obj(2,"<< /Type /Pages /Kids [3 0 R] /Count 1 >>");
                obj(3,"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 "+sw+" "+sh+"] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>");
                offsets.Add(fs.Position);write("4 0 obj\n<< /Type /XObject /Subtype /Image /Width "+w+" /Height "+h+" /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length "+img.Length+" >>\nstream\n");
                img.Position=0;img.CopyTo(fs);write("\nendstream\nendobj\n");
                string stream="q "+sw+" 0 0 "+sh+" 0 0 cm /Im0 Do Q\n";
                obj(5,"<< /Length "+Encoding.ASCII.GetByteCount(stream)+" >>\nstream\n"+stream+"endstream");
                long xref=fs.Position;write("xref\n0 6\n0000000000 65535 f \n");foreach(long o in offsets)write(o.ToString("D10",CultureInfo.InvariantCulture)+" 00000 n \n");
                write("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n"+xref+"\n%%EOF\n");
            }
        }
        static void ZipOne(string s,string d)
        {
            using(var fs=new FileStream(d,FileMode.CreateNew,FileAccess.Write))
            using(var zip=new ZipArchive(fs,ZipArchiveMode.Create,false,Encoding.UTF8)){
                var entry=zip.CreateEntry(Path.GetFileName(s),CompressionLevel.Optimal);
                using(var source=File.OpenRead(s))using(var target=entry.Open())source.CopyTo(target);
            }
        }
        // Validate every member first. Never extract absolute paths, ADS, symlinks,
        // reparse points, or traversal. This ZIP-only implementation is deliberately conservative.
        static void Unzip(string input,string dest)
        {
            using(var fs=File.OpenRead(input))
            using(var zip=new ZipArchive(fs,ZipArchiveMode.Read,false,Encoding.UTF8)){
                string root=Path.GetFullPath(dest)+Path.DirectorySeparatorChar;
                if(zip.Entries.Count>100000)throw new IOException("Архив содержит слишком много элементов.");
                long total=0;var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach(var e in zip.Entries){
                    ValidateZipEntry(e,root,seen);
                    if(e.Length>10L*1024*1024*1024-total)throw new IOException("Размер распаковки превышает 10 ГБ.");
                    total+=e.Length;
                }
                Directory.CreateDirectory(dest);
                foreach(var e in zip.Entries){
                    string output=Path.GetFullPath(Path.Combine(root,e.FullName.Replace('/',Path.DirectorySeparatorChar)));
                    if(String.IsNullOrEmpty(e.Name)){Directory.CreateDirectory(output);continue;}
                    Directory.CreateDirectory(Path.GetDirectoryName(output));
                    using(var from=e.Open())using(var to=new FileStream(output,FileMode.CreateNew,FileAccess.Write)){
                        byte[] buffer=new byte[65536];long remaining=e.Length;int count;
                        while((count=from.Read(buffer,0,buffer.Length))>0){
                            if(count>remaining)throw new IOException("Несоответствие размера файла в ZIP.");
                            to.Write(buffer,0,count);remaining-=count;
                        }
                        if(remaining!=0)throw new IOException("Неполная распаковка ZIP.");
                    }
                }
            }
        }
        sealed class SevenEntry {internal string Name;internal long Size;internal bool Folder;}
        static async Task Unpack7z(string input,string dest)
        {
            string listing=await Run(SevenZip,new[]{"l","-slt","-sccUTF-8","--",input},120).ConfigureAwait(false);
            int start=listing.IndexOf("----------",StringComparison.Ordinal);
            if(start<0)throw new IOException("Некорректный архив.");
            var list=new List<SevenEntry>();SevenEntry current=null;
            string root=Path.GetFullPath(dest)+Path.DirectorySeparatorChar;
            var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach(string raw in listing.Substring(start).Split('\n')){
                string line=raw.TrimEnd('\r');
                if(line.StartsWith("Path = ",StringComparison.Ordinal)){
                    current=new SevenEntry{Name=line.Substring(7)};list.Add(current);
                }else if(current!=null&&line.StartsWith("Size = ",StringComparison.Ordinal)){
                    long size;if(!Int64.TryParse(line.Substring(7),out size)||size<0)throw new IOException("Некорректный размер.");
                    current.Size=size;
                }else if(current!=null&&line.StartsWith("Folder = +",StringComparison.Ordinal))current.Folder=true;
                else if(current!=null && line.StartsWith("Attributes = ",StringComparison.Ordinal) && line.Substring(13).StartsWith("D"))current.Folder=true;
                else if(current!=null&& (line.StartsWith("Symbolic Link = ",StringComparison.Ordinal)||line.StartsWith("Hard Link = ",StringComparison.Ordinal)))throw new IOException("Архив содержит ссылку.");
            }
            if(list.Count==0||list.Count>100000)throw new IOException("Некорректное число элементов.");
            long total=0;
            foreach(var e in list){
                SafeMember(e.Name,root,seen);
                if(e.Size>10L*1024*1024*1024-total)throw new IOException("Размер распаковки превышает 10 ГБ.");
                total+=e.Size;
            }
            Directory.CreateDirectory(dest);
            foreach(var e in list){
                string output=Path.GetFullPath(Path.Combine(root,e.Name.Replace('/',Path.DirectorySeparatorChar)));
                if(e.Folder){Directory.CreateDirectory(output);continue;}
                Directory.CreateDirectory(Path.GetDirectoryName(output));
                // 7z never receives an output path. Stream one exact member into a
                // newly-created regular file controlled by us. Enforce declared size.
                var info=new ProcessStartInfo(SevenZip,String.Join(" ",new[]{"x","-so","-spd","-y","-bd","--",input,e.Name}.Select(Quote))){
                    WorkingDirectory=Path.GetDirectoryName(SevenZip),UseShellExecute=false,CreateNoWindow=true,
                    RedirectStandardInput=true,RedirectStandardOutput=true,RedirectStandardError=true};
                using(var p=Process.Start(info))
                using(var target=new FileStream(output,FileMode.CreateNew,FileAccess.Write)){
                    p.StandardInput.Close();
                    var errors=p.StandardError.ReadToEndAsync();
                    var copying=Task.Run(()=>{
                        byte[] buffer=new byte[65536];long done=0;int n;
                        while((n=p.StandardOutput.BaseStream.Read(buffer,0,buffer.Length))>0){
                            done+=n;if(done>e.Size)throw new IOException("Размер файла больше заявленного.");
                            target.Write(buffer,0,n);
                        }
                        if(done!=e.Size)throw new IOException("Неполная распаковка.");
                    });
                    var completed=await Task.WhenAny(copying,Task.Delay(300000)).ConfigureAwait(false);
                    if(completed!=copying){try{p.Kill();}catch{};throw new IOException("Превышено время распаковки.");}
                    try{await copying.ConfigureAwait(false);}catch{try{p.Kill();}catch{};throw;}
                    if(!await Task.Run(()=>p.WaitForExit(30000)).ConfigureAwait(false)){p.Kill();throw new IOException("Превышено время завершения.");}
                    await errors.ConfigureAwait(false);
                    if(p.ExitCode!=0)throw new IOException("7-Zip: "+Tail(errors.Result,1000));
                }
            }
        }
        static void SafeMember(string member,string root,HashSet<string> seen)
        {
            string name=member.Replace('/',Path.DirectorySeparatorChar);
            if(name.IndexOfAny(new[]{':','\r','\n','\0'})>=0||Path.IsPathRooted(name)||name.Split('\\').Any(p=>p==".."||p=="."||p.EndsWith(" ")||p.EndsWith(".")))
                throw new IOException("Опасный путь в архиве.");
            string output=Path.GetFullPath(Path.Combine(root,name));
            if(!output.StartsWith(root,StringComparison.OrdinalIgnoreCase)||!seen.Add(output.TrimEnd('\\')))throw new IOException("Опасный или повторяющийся путь в архиве.");
            foreach(var p in name.Split('\\')){
                string stem=p.Split('.')[0].ToUpperInvariant();
                if(stem=="CON"||stem=="NUL"||stem=="PRN"||stem=="AUX"||
                    (stem.Length==4&&(stem.StartsWith("COM")||stem.StartsWith("LPT"))&&Char.IsDigit(stem[3])))
                    throw new IOException("Зарезервированное имя Windows в архиве.");
            }
        }
        static void ValidateZipEntry(ZipArchiveEntry e,string root,HashSet<string> seen)
        {
            string name=e.FullName.Replace('/',Path.DirectorySeparatorChar);
            if(name.IndexOf(':')>=0||Path.IsPathRooted(name)||name.Split('\\').Any(p=>p==".."||p=="."||p.EndsWith(" ")||p.EndsWith(".")))
                throw new IOException("Опасный путь в ZIP.");
            string output=Path.GetFullPath(Path.Combine(root,name));
            if(!output.StartsWith(root,StringComparison.OrdinalIgnoreCase)||!seen.Add(output.TrimEnd('\\')))throw new IOException("Опасный или повторяющийся путь в ZIP.");
            // ZIP external attrs are unavailable on .NET 4.5; extraction via streams
            // creates ordinary files, never any links or reparse points.
            foreach(var p in name.Split('\\')){
                string stem=p.Split('.')[0].ToUpperInvariant();
                if(stem=="CON"||stem=="NUL"||stem=="PRN"||stem=="AUX"||
                    (stem.Length==4&&(stem.StartsWith("COM")||stem.StartsWith("LPT"))&&Char.IsDigit(stem[3])))
                    throw new IOException("Зарезервированное имя Windows в ZIP.");
            }
        }
        static void ToUtf8(string s,string d)
        {
            if(new FileInfo(s).Length>32L*1024*1024)throw new IOException("Ограничение 32 МБ для текста.");
            byte[] data=File.ReadAllBytes(s);
            string content;
            try{
                if(data.Length>=2&&data[0]==0xff&&data[1]==0xfe)content=new UnicodeEncoding(false,false,true).GetString(data,2,data.Length-2);
                else if(data.Length>=2&&data[0]==0xfe&&data[1]==0xff)content=new UnicodeEncoding(true,false,true).GetString(data,2,data.Length-2);
                else{content=new UTF8Encoding(false,true).GetString(data);if(content.Length>0&&content[0]=='\ufeff')content=content.Substring(1);}
            }catch(DecoderFallbackException){throw new IOException("Повреждённая или неизвестная кодировка; автоматически не угадываем.");}
            File.WriteAllText(d,content,new UTF8Encoding(false));
        }
        internal static async Task<string> Execute(string input,Conversion format,string directory)
        {
            var source=new FileInfo(input);
            if(!source.Exists||!Core.Matches(input,format))throw new IOException("Недоступный или неподходящий исходник.");
            string dest=String.IsNullOrWhiteSpace(directory)?source.DirectoryName:directory;
            string tempFolder=Path.Combine(dest,".rondo-"+Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tempFolder);
            try{
                // Null target means retain the input extension, except unpack produces directory.
                bool folder=format.Command.StartsWith("unpack")||format.Command=="pdf-explode"||format.Command=="pdf-split"||format.Command=="slides-png";
                string ext=format.Target??source.Extension.TrimStart('.');
                string tmp=Path.Combine(tempFolder,folder?"out":"out."+ext);
                await format.Handler(source.FullName,tmp).ConfigureAwait(false);
                if(folder?!Directory.Exists(tmp):!File.Exists(tmp))throw new IOException("Инструмент не создал результат.");
                if(!folder&&new FileInfo(tmp).Length==0&&format.Command!="pdf-txt"&&format.Command!="text-utf8")throw new IOException("Пустой результат.");
                string basename=Path.GetFileNameWithoutExtension(input)+format.Suffix;
                for(int i=0;i<10000;i++){
                    string target=Path.Combine(dest,basename+(i==0?"":" ("+i+")")+(folder?"":"."+ext));
                    try{if(folder)Directory.Move(tmp,target);else File.Move(tmp,target);return target;}
                    catch(IOException){if(!File.Exists(target)&&!Directory.Exists(target))throw;}
                }
                throw new IOException("Не удалось выбрать безопасное имя результата.");
            }finally{if(Directory.Exists(tempFolder))Directory.Delete(tempFolder,true);}
        }
    }
}
