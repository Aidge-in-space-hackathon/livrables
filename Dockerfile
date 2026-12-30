# Toutes les dépendances du Makefile dans une image, identique sous Windows, macOS et Linux :
# compilateur croisé pour la carte, émulateur ARM, simulateur Verilog, PyTorch, ssh, police pour les planches.
#   docker build -t aidge-livrable .
#   docker run --rm -v "${PWD}:/app" aidge-livrable make test
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y --no-install-recommends \
      make gcc-arm-linux-gnueabihf libc6-dev-armhf-cross qemu-user-static \
      g++ verilator \
      python3 python3-pip \
      curl ca-certificates openssh-client fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*
COPY requirements.txt /tmp/
RUN pip install --break-system-packages --no-cache-dir -r /tmp/requirements.txt
WORKDIR /app
