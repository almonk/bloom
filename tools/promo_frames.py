"""Frames the pictures GR_LABTEST=promo takes, with a caption, onto the Desktop. Run in a folder with shots/ (the pictures) and src/ (the photos)."""
import subprocess, os
from concurrent.futures import ThreadPoolExecutor
T=os.getcwd(); OUT=os.path.expanduser("~/Desktop/Bloom screenshots")
S=[("film","The look of real film","Twenty-five film stocks, from Portra to Tri-X, each previewed on the photo in front of you.","Jetty"),
("library","Your whole library, at a glance","Stars, favourites, keywords and smart albums keep every shoot easy to find.","Waterfall"),
("loupe","Look closer with the Loupe","Glide over any photo to see its real pixels, film and all.","Lioness"),
("compare","Compare side by side","Hold your pick on the left and step through the rest on the right.","Castle"),
("table","Lay it out on a light table","Move and size photos freely until the set feels right, then export the whole table.","Black sand"),
("projects","Every trip in its place","Projects and albums organise your photos without moving a single file.","Back street"),
("adjust","Adjust it like a darkroom","Exposure, grain, halation, push and print contrast, all without touching the original.","Two cameras"),
("crop","Straighten up and crop","Square, 4:5, 16:9, even XPan. Your original stays whole.","Plane wreck"),
("export","Ready for Instagram, or for print","Export full size and every Instagram shape in one go.","Brooklyn"),
("light","As light or dark as you like","One slider takes the whole app from daylight grey to black.","Red church"),
("places","See where every photo was taken","Pins on a map. Drag photos onto it, or find a place by name.","Waterfall"),
("cine","Film from the cinema","Motion picture stocks, with the red glow around lights that CineStill is known for.","Broadway"),
("mono","Black and white with real grain","Tri-X, HP5, T-Max, Delta and more.","Highland road"),
("navigator","Get right in there","Zoom to every pixel, with a small map of the photo to steer by.","Manarola"),
("glass","The Loupe works in Compare too","Check the detail on either photo without leaving the pair.","Castle"),
("shortcuts","Everything is a key away","Press ? to see every shortcut.","Shutters"),
("import","Bring photos in from anywhere","Your camera, a memory card, the Photos app or any folder.","Balloons"),
("import-camera","Plug in your GR","New photos are checked already. The ones you have are left alone.","Jetty"),
("import-photos","Straight from the Photos app","Pick an album, or a few favourites. Your Photos library stays as it is.","Black sand"),
("import-card","Or from a memory card","Everything on it at once, sorted into a project for each day.","Hoodoos"),
("import-large","Look before you import","Double-click any photo to see it large.","Fjord"),
("import-list","See it as a list","Names, dates and sizes, line by line.","Canyon"),
("import-light","At home in the light","Import follows the brightness you choose.","Blue lagoon")]
os.makedirs(OUT+"/Windows only",exist_ok=True); os.makedirs("html",exist_ok=True)
CSS="""*{margin:0;box-sizing:border-box}html,body{width:1440px;height:900px;overflow:hidden;background:transparent}
.bg{position:absolute;inset:-170px;background-size:cover;background-position:center;filter:blur(46px) saturate(.9) brightness(.62)}
.dim{position:absolute;inset:0;background:rgba(12,12,13,.34)}
h1{position:absolute;top:32px;width:100%;text-align:center;font:600 38px/44px 'SF Pro Display',-apple-system;color:#fff;letter-spacing:-.2px}
p{position:absolute;top:80px;width:100%;text-align:center;font:400 18px/24px 'SF Pro Text',-apple-system;color:rgba(255,255,255,.82)}
.w{position:absolute;width:1240px;height:740px;border-radius:13px;overflow:hidden;background-size:1240px 740px}
.s{box-shadow:0 0 0 .5px rgba(0,0,0,.7),0 24px 60px rgba(0,0,0,.5)}
.e{position:absolute;inset:0;border-radius:13px;box-shadow:inset 0 0 0 .5px rgba(255,255,255,.22)}
i{position:absolute;top:19px;width:14px;height:14px;border-radius:50%;box-shadow:inset 0 0 0 1px rgba(255,255,255,.28)}"""
def win(n,st): return f'<div class="w {st}" style="background-image:url(file://{T}/shots/{n}.png);'+('left:100px;top:126px' if st else 'left:0;top:0')+'">'+''.join(f'<i style="left:{x-7}px;background:{c}"></i>' for x,c in ((19.5,'#f9544f'),(42.5,'#ffb900'),(65.5,'#00c000')))+'<div class=e></div></div>'
def shot(html,out,w,h,k):
    open(f"html/{k}.html","w").write(f"<meta charset=utf-8><style>{CSS}</style>{html}")
    subprocess.run(["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome","--headless=new",f"--user-data-dir={T}/chrome{k}","--no-first-run","--hide-scrollbars","--allow-file-access-from-files","--default-background-color=00000000","--force-device-scale-factor=2",f"--window-size={w},{h}","--timeout=4000",f"--screenshot={out}",f"file://{T}/html/{k}.html"],capture_output=True,timeout=50)
jobs=[]
for i,(n,t,s,bg) in enumerate(S,1):
    subprocess.run(["magick",f"src/{bg}.jpg","-resize","1600x1000^",f"html/{n}.jpg"])
    jobs.append((f'<div class=bg style="background-image:url(file://{T}/html/{n}.jpg)"></div><div class=dim></div><h1>{t}</h1><p>{s}</p>'+win(n,"s"),f"{OUT}/{i:02d} {n}.png",1440,900,n))
    jobs.append((win(n,""),f"{OUT}/Windows only/{i:02d} {n}.png",1240,740,n+"-w"))
with ThreadPoolExecutor(4) as x: list(x.map(lambda j: shot(*j),jobs))
