# Media processing: ffmpeg, ImageMagick, exiftool, mediainfo, image optimizers.
#   drun media ffmpeg -ss 00:01:00 -to 00:01:30 -i in.mp4 -c copy clip.mp4
#   drun media exiftool -all= -overwrite_original *.jpg
FROM alpine:3.25

RUN apk add --no-cache \
      bash exiftool ffmpeg imagemagick imagemagick-heic imagemagick-jpeg \
      imagemagick-jxl imagemagick-svg imagemagick-tiff imagemagick-webp \
      jpegoptim mediainfo optipng pngquant

WORKDIR /work
CMD ["bash"]
